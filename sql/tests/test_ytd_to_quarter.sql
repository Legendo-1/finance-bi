-- Test: YTD -> quarter derivation, restatements, tag priority, calendar/fiscal labels and the pivot.
-- Inserts synthetic facts for a fake company inside a transaction, checks core.v_metric_quarter and
-- core.fact_financials, then ROLLS BACK: the database is left unchanged. Prints PASS/FAIL per check
-- and raises an error if any check fails.
-- Run: python -m pipeline test-sql   (or open in SSMS and execute)
USE FinanceDW;
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;

---------------------------------------------------------------- fake company (fiscal year ends in September)
DECLARE @cik int = 999999999;

INSERT INTO core.dim_sector (sector_name) VALUES (N'__test__');
DECLARE @sector_key int = SCOPE_IDENTITY();

INSERT INTO core.dim_company (cik, ticker, company_name, sec_name, sector_key, fiscal_year_end_month)
VALUES (@cik, '__TEST', N'Test company', N'TEST COMPANY', @sector_key, 9);
DECLARE @company_key int = SCOPE_IDENTITY();

/* Fiscal year 2024 (52 weeks): 1 Oct 2023 - 28 Sep 2024
     Q1 2023-10-01 .. 2023-12-30   calendar 2023 Q4 (midpoint mid-Nov)
     Q2 2023-12-31 .. 2024-03-30   calendar 2024 Q1
     Q3 2024-03-31 .. 2024-06-29   calendar 2024 Q2
     Q4 2024-06-30 .. 2024-09-28   calendar 2024 Q3
   Filings: A1-A3 = the 10-Qs, K1 = the 10-K, B2 = next year's Q2 10-Q (restated comparative), E1 = 8-K,
            K3 = the 10-K two years later (full year restated, more than 18 months after the period),
            C1 = a late filing that is the only source for its period */
DECLARE @RFCC varchar(100) = 'RevenueFromContractWithCustomerExcludingAssessedTax';

INSERT INTO stg.companyfacts (cik, taxonomy, tag, unit, period_start, period_end, val, accn, form, filed, run_id)
SELECT @cik, 'us-gaap', tag, 'USD', s, e, v, accn, form, filed, -1
FROM (VALUES
    -- revenue: reported per quarter
    (@RFCC,      '2023-10-01', '2023-12-30', 100, 'TEST-A1', '10-Q', '2024-02-01'),
    ('Revenues', '2023-10-01', '2023-12-30', 101, 'TEST-A1', '10-Q', '2024-02-01'), -- lower-priority tag: ignored
    (@RFCC,      '2023-10-01', '2023-12-30', 999, 'TEST-E1', '8-K',  '2024-03-01'), -- 8-K: ignored
    (@RFCC,      '2023-12-31', '2024-03-30', 110, 'TEST-A2', '10-Q', '2024-05-01'),
    (@RFCC,      '2023-12-31', '2024-03-30', 115, 'TEST-B2', '10-Q', '2025-05-01'), -- restated later: wins
    ('Revenues', '2024-03-31', '2024-06-29', 120, 'TEST-A3', '10-Q', '2024-08-01'), -- only the priority-2 tag
    (@RFCC,      '2023-10-01', '2024-06-29', 330, 'TEST-A3', '10-Q', '2024-08-01'), -- nine months YTD
    (@RFCC,      '2023-10-01', '2024-09-28', 470, 'TEST-K1', '10-K', '2024-11-01'), -- full year
    (@RFCC,      '2024-06-30', '2024-09-28', 470, 'TEST-K1', '10-K', '2024-11-01'), -- mis-tagged Q4 (= FY): loses
    (@RFCC,      '2023-10-01', '2024-09-28', 900, 'TEST-K3', '10-K', '2026-11-01'), -- restated > 18 months later: ignored
    ('NetIncomeLoss', '2023-10-01', '2023-12-30', 7, 'TEST-C1', '10-Q', '2026-05-01'), -- only source, late: used
    -- cost of revenue, Q1 only: gross profit must be derived as 100 - 40 = 60
    ('CostOfRevenue', '2023-10-01', '2023-12-30', 40, 'TEST-A1', '10-Q', '2024-02-01'),
    -- operating cash flow: only year-to-date, as in real cash flow statements
    ('NetCashProvidedByUsedInOperatingActivities', '2023-10-01', '2023-12-30',  30, 'TEST-A1', '10-Q', '2024-02-01'),
    ('NetCashProvidedByUsedInOperatingActivities', '2023-10-01', '2024-03-30',  70, 'TEST-A2', '10-Q', '2024-05-01'),
    ('NetCashProvidedByUsedInOperatingActivities', '2023-10-01', '2024-06-29', 120, 'TEST-A3', '10-Q', '2024-08-01'),
    ('NetCashProvidedByUsedInOperatingActivities', '2023-10-01', '2024-09-28', 180, 'TEST-K1', '10-K', '2024-11-01')
) AS x (tag, s, e, v, accn, form, filed);

---------------------------------------------------------------- expected quarters
DECLARE @expected TABLE (
    metric varchar(30), date_key int, fiscal_year smallint, fiscal_quarter tinyint,
    value decimal(28,6), method varchar(12), test_case nvarchar(100));

INSERT INTO @expected VALUES
    ('revenue',             20234, 2024, 1, 100, 'direct',      N'Q1 direct; 8-K and lower-priority tag ignored'),
    ('revenue',             20241, 2024, 2, 115, 'direct',      N'Q2 restatement: latest filed within 18 months wins'),
    ('revenue',             20242, 2024, 3, 120, 'direct',      N'Q3 from priority-2 tag (tag switch)'),
    ('revenue',             20243, 2024, 4, 140, 'fy_minus_9m', N'Q4 = FY 470 - 9M 330, beats mis-tagged Q4 and the late FY restatement'),
    ('net_income',          20234, 2024, 1,   7, 'direct',      N'Late filing used when it is the only source'),
    ('cost_of_revenue',     20234, 2024, 1,  40, 'direct',      N'Cost of revenue Q1'),
    ('operating_cash_flow', 20234, 2024, 1,  30, 'direct',      N'OCF Q1 = 3-month YTD'),
    ('operating_cash_flow', 20241, 2024, 2,  40, 'ytd_diff',    N'OCF Q2 = H1 70 - Q1 30'),
    ('operating_cash_flow', 20242, 2024, 3,  50, 'ytd_diff',    N'OCF Q3 = 9M 120 - H1 70'),
    ('operating_cash_flow', 20243, 2024, 4,  60, 'fy_minus_9m', N'OCF Q4 = FY 180 - 9M 120');

---------------------------------------------------------------- compare with core.v_metric_quarter
DECLARE @results TABLE (ok bit, line nvarchar(400));

INSERT INTO @results (ok, line)
SELECT CASE WHEN a.value = e.value AND a.method = e.method
             AND a.fiscal_year = e.fiscal_year AND a.fiscal_quarter = e.fiscal_quarter THEN 1 ELSE 0 END,
       CONCAT(e.test_case, ' | expected ', e.value, ' ', e.method, ' FY', e.fiscal_year, ' Q', e.fiscal_quarter,
              ' | actual ', COALESCE(CAST(a.value AS varchar(40)), 'missing'), ' ', a.method,
              ' FY', a.fiscal_year, ' Q', a.fiscal_quarter)
FROM @expected AS e
LEFT JOIN core.v_metric_quarter AS a
  ON a.company_key = @company_key AND a.metric = e.metric AND a.date_key = e.date_key;

-- no unexpected extra rows for the fake company
INSERT INTO @results (ok, line)
SELECT CASE WHEN COUNT(*) = 0 THEN 1 ELSE 0 END,
       CONCAT(N'No unexpected quarter rows | extra rows: ', COUNT(*))
FROM core.v_metric_quarter AS a
WHERE a.company_key = @company_key
  AND NOT EXISTS (SELECT 1 FROM @expected AS e WHERE e.metric = a.metric AND e.date_key = a.date_key);

---------------------------------------------------------------- pivot into core.fact_financials
EXEC core.usp_load_fact_financials;   -- rebuilds the whole table; undone by the ROLLBACK below

INSERT INTO @results (ok, line)
SELECT CASE WHEN f.revenue = 100 AND f.gross_profit = 60 AND f.gross_profit_is_derived = 1
             AND f.operating_cash_flow = 30 AND f.quarter_end_date = '2023-12-30' THEN 1 ELSE 0 END,
       CONCAT(N'Pivot Q1: revenue 100, derived gross profit 60, OCF 30 | actual ',
              f.revenue, ', ', f.gross_profit, ' (derived=', f.gross_profit_is_derived, '), ', f.operating_cash_flow)
FROM (SELECT 1 AS one) AS dummy
LEFT JOIN core.fact_financials AS f ON f.company_key = @company_key AND f.date_key = 20234;

INSERT INTO @results (ok, line)
SELECT CASE WHEN COUNT(*) = 4 THEN 1 ELSE 0 END, CONCAT(N'Pivot: 4 company-quarters | actual ', COUNT(*))
FROM core.fact_financials WHERE company_key = @company_key;

---------------------------------------------------------------- report, undo, fail loudly
DECLARE @report nvarchar(max) = (
    SELECT STRING_AGG(CONCAT(CASE ok WHEN 1 THEN N'PASS  ' ELSE N'FAIL  ' END, line), NCHAR(10))
    FROM @results);
DECLARE @failed int = (SELECT COUNT(*) FROM @results WHERE ok = 0);
DECLARE @total int = (SELECT COUNT(*) FROM @results);

ROLLBACK TRANSACTION;

PRINT @report;
PRINT CONCAT(N'test_ytd_to_quarter: ', @total - @failed, N'/', @total, N' passed');

IF @failed > 0
    THROW 50000, 'test_ytd_to_quarter failed', 1;
GO
