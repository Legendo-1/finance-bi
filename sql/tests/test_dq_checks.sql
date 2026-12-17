-- Test: every data quality check fires on bad data.
-- Inserts a fake company with deliberately broken facts and guidance inside a transaction, rebuilds
-- core.fact_financials, runs dq.usp_run_checks and expects findings for the fake company from each
-- check. Then ROLLS BACK: the database (including dq.* history) is left unchanged.
-- Run: python -m pipeline test-sql   (or open in SSMS and execute)
USE FinanceDW;
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRANSACTION;

---------------------------------------------------------------- fake company (fiscal year = calendar year)
DECLARE @cik int = 999999998;

INSERT INTO core.dim_sector (sector_name) VALUES (N'__dqtest__');
DECLARE @sector_key int = SCOPE_IDENTITY();

INSERT INTO core.dim_company (cik, ticker, company_name, sec_name, sector_key, fiscal_year_end_month)
VALUES (@cik, '__DQTEST', N'DQ test company', N'DQ TEST COMPANY', @sector_key, 12);
DECLARE @company_key int = SCOPE_IDENTITY();

DECLARE @RFCC varchar(100) = 'RevenueFromContractWithCustomerExcludingAssessedTax';

INSERT INTO stg.companyfacts (cik, taxonomy, tag, unit, period_start, period_end, val, accn, form, filed, run_id)
SELECT @cik, 'us-gaap', tag, 'USD', s, e, v, accn, form, filed, -1
FROM (VALUES
    (@RFCC,         '2024-01-01', '2024-03-31', 100000000, 'DQ-A1', '10-Q', '2024-05-01'),
    (@RFCC,         '2024-04-01', '2024-06-30', 100000000, 'DQ-A2', '10-Q', '2024-08-01'),
    (@RFCC,         '2024-07-01', '2024-09-30', 100000000, 'DQ-A3', '10-Q', '2024-11-01'),
    (@RFCC,         '2024-01-01', '2024-09-30', 320000000, 'DQ-A3', '10-Q', '2024-11-01'), -- 9M <> Q1+Q2+Q3
    (@RFCC,         '2024-01-01', '2024-12-31', 250000000, 'DQ-K1', '10-K', '2025-02-01'),
    (@RFCC,         '2024-01-01', '2024-12-31', 260000000, 'DQ-K2', '10-K', '2026-02-01'), -- FY restated, 9M not
    (@RFCC,         '2025-04-01', '2025-06-30', 100000000, 'DQ-A5', '10-Q', '2025-08-01'), -- 2025 Q1 missing
    ('GrossProfit', '2024-01-01', '2024-03-31', 150000000, 'DQ-A1', '10-Q', '2024-05-01')  -- 150% margin
) AS x (tag, s, e, v, accn, form, filed);
-- Q4 2024 revenue = FY 260 - 9M 320 = -60; quarters sum to 240 vs full year 260.

EXEC core.usp_load_fact_financials;   -- rebuilds the whole table; undone by the ROLLBACK below

-- Give Q4 the fiscal label of Q3: a duplicate fiscal quarter that also contradicts the calendar.
UPDATE core.fact_financials SET fiscal_quarter = 3 WHERE company_key = @company_key AND date_key = 20244;

INSERT INTO core.fact_guidance (company_key, fiscal_year, fiscal_quarter, date_key,
                                revenue_low, revenue_high, revenue_mid, issued_date, source_url)
VALUES (@company_key, 2025, 1, 20251, 200000000, 100000000, 150000000, '2025-02-01', NULL),  -- low > high, past
       (@company_key, 2027, 1, 20271, 100000000, 110000000, 105000000, '2026-11-01', NULL);  -- future quarter

-- Staging guidance: one row for a ticker that is not a company, one quarter entered twice.
INSERT INTO stg.guidance (ticker, fiscal_year, fiscal_quarter, revenue_low_musd, revenue_high_musd, issued_date, source_url)
VALUES ('__NOPE',   2025, 1, 100, 110, '2025-02-01', NULL),
       ('__DQTEST', 2026, 1, 100, 110, '2026-02-01', NULL),
       ('__DQTEST', 2026, 1, 105, 115, '2026-02-15', NULL);

---------------------------------------------------------------- run the checks
DECLARE @run_id int;
INSERT INTO etl.etl_run_log (run_type) VALUES ('dq-test');
SET @run_id = SCOPE_IDENTITY();

DECLARE @summary TABLE (check_name varchar(50), severity varchar(10), affected_rows int);
INSERT INTO @summary EXEC dq.usp_run_checks @run_id = @run_id;

---------------------------------------------------------------- expected findings for the fake company
DECLARE @expected TABLE (check_name varchar(50), severity varchar(10), test_case nvarchar(200));
INSERT INTO @expected VALUES
    ('duplicate_fiscal_quarter',  'error',   N'Two calendar quarters labelled FY2024 Q3'),
    ('fiscal_calendar_mismatch',  'error',   N'2024 Q4 labelled as fiscal Q3'),
    ('negative_revenue_or_capex', 'error',   N'Q4 revenue = 260 - 320 = -60'),
    ('guidance_invalid_range',    'error',   N'Guidance low 200 > high 100'),
    ('quarter_sum_vs_full_year',  'warning', N'Quarters 240 vs full year 260'),
    ('mixed_restatement',         'warning', N'Full year restated (+4%), nine months not'),
    ('margin_out_of_range',       'warning', N'Gross margin 150%'),
    ('missing_metric',            'warning', N'No operating income, net income, cash flow, capex'),
    ('missing_quarter',           'warning', N'2025 Q1 missing between 2024 Q1 and 2025 Q2'),
    ('stale_company',             'warning', N'Latest quarter 2025 Q2'),
    ('guidance_actual_missing',   'warning', N'Guidance for 2025 Q1, no actual'),
    ('guidance_duplicate',        'warning', N'FY2026 Q1 entered twice'),
    ('guidance_not_reported_yet', 'info',    N'Guidance for 2027 Q1');

DECLARE @results TABLE (ok bit, line nvarchar(400));

INSERT INTO @results (ok, line)
SELECT CASE WHEN n.findings > 0 AND r.severity = e.severity THEN 1 ELSE 0 END,
       CONCAT(e.check_name, ': ', e.test_case, ' | findings ', n.findings, ', severity ', r.severity)
FROM @expected AS e
LEFT JOIN dq.check_results AS r ON r.run_id = @run_id AND r.check_name = e.check_name
CROSS APPLY (SELECT COUNT(*) AS findings FROM dq.check_findings AS f
             WHERE f.run_id = @run_id AND f.check_name = e.check_name AND f.company_key = @company_key) AS n;

INSERT INTO @results (ok, line)
SELECT CASE WHEN COUNT(*) = 1 THEN 1 ELSE 0 END,
       CONCAT(N'negative_revenue_or_capex detail names -60.0 MUSD | matching findings: ', COUNT(*))
FROM dq.check_findings
WHERE run_id = @run_id AND check_name = 'negative_revenue_or_capex' AND company_key = @company_key
  AND detail LIKE N'%-60.0 MUSD%';

INSERT INTO @results (ok, line)
SELECT CASE WHEN COUNT(*) = 1 THEN 1 ELSE 0 END,
       CONCAT(N'guidance_unknown_ticker: row for __NOPE reported | matching findings: ', COUNT(*))
FROM dq.check_findings
WHERE run_id = @run_id AND check_name = 'guidance_unknown_ticker' AND detail LIKE N'[_][_]NOPE %';

INSERT INTO @results (ok, line)
SELECT CASE WHEN COUNT(*) = 15 THEN 1 ELSE 0 END,
       CONCAT(N'Summary returned for all 15 checks | actual ', COUNT(*))
FROM @summary;

---------------------------------------------------------------- report, undo, fail loudly
DECLARE @report nvarchar(max) = (
    SELECT STRING_AGG(CONCAT(CASE ok WHEN 1 THEN N'PASS  ' ELSE N'FAIL  ' END, line), NCHAR(10))
    FROM @results);
DECLARE @failed int = (SELECT COUNT(*) FROM @results WHERE ok = 0);
DECLARE @total int = (SELECT COUNT(*) FROM @results);

ROLLBACK TRANSACTION;

PRINT @report;
PRINT CONCAT(N'test_dq_checks: ', @total - @failed, N'/', @total, N' passed');

IF @failed > 0
    THROW 50000, 'test_dq_checks failed', 1;
GO
