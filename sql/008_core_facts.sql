-- 008: quarterly facts.
--   core.v_metric_period   one value per company / metric / reported period (quarter, H1, 9M, FY)
--   core.v_metric_quarter  long: one row per company / calendar quarter / metric, with lineage
--   core.fact_financials   wide: one row per company / calendar quarter, one column per metric (for Power BI)
USE FinanceDW;
GO

/*
How a quarterly value is found (see docs/decisions.md):
  1. Facts from 10-Q/10-K filings in USD whose tag is in core.tag_mapping.
  2. Restatements: the same tag and period appears in several filings (original + later comparatives).
     Keep the latest value filed within 18 months after the period end: the original filing or the
     comparative a year later. A 10-K also repeats the full year two years back, and that copy may be
     restated for a later divestiture (WDC without flash, Dell without VMware) while the nine-month
     figures are not, so full year - nine months would mix two bases. Later copies are used only for
     periods never filed within 18 months.
  3. Tag priority: if several mapped tags cover the same period, keep the lowest priority number.
  4. Classify each period by length: 1 = quarter, 2 = half year, 3 = nine months, 4 = full year.
     Income statements report quarters directly; cash flow statements only report year-to-date (YTD),
     and no filing reports the fourth quarter on its own (the 10-K is annual).
  5. Quarter value = YTD(n quarters) - YTD(n-1 quarters) with the SAME start date, where a directly
     reported 3-month value is preferred for Q1-Q3 and full year - nine months for Q4.
  6. Calendar quarter = the calendar quarter containing the quarter's midpoint, i.e. most of its days
     (NVIDIA Aug-Oct -> Q3, as analysts calendarise it; 52/53-week quarters ending 1 Oct -> Q3).
     Fiscal year/quarter come from the company's fiscal year end month (dim_company), never from the
     filing's fy/fp fields, which describe the filing and not the fact (and are sometimes wrong).
*/
CREATE OR ALTER VIEW core.v_metric_period
AS
WITH facts AS (
    SELECT d.company_key, m.metric, m.priority, f.tag, f.period_start, f.period_end, f.val, f.accn, f.filed,
           ROW_NUMBER() OVER (PARTITION BY f.cik, f.tag, f.period_start, f.period_end
                              ORDER BY CASE WHEN f.filed <= DATEADD(month, 18, f.period_end) THEN 0 ELSE 1 END,
                                       f.filed DESC, f.accn DESC) AS rn_latest,
           -- the value as first reported: differs from val when the period was restated
           FIRST_VALUE(f.val) OVER (PARTITION BY f.cik, f.tag, f.period_start, f.period_end
                                    ORDER BY f.filed, f.accn ROWS UNBOUNDED PRECEDING) AS first_val
    FROM stg.companyfacts AS f
    JOIN core.tag_mapping AS m ON m.tag = f.tag
    JOIN core.dim_company AS d ON d.cik = f.cik
    WHERE f.unit = 'USD'
      AND f.period_start IS NOT NULL
      AND (f.form LIKE '10-Q%' OR f.form LIKE '10-K%')
),
best_tag AS (
    SELECT company_key, metric, tag, period_start, period_end, val, accn, filed, first_val,
           ROW_NUMBER() OVER (PARTITION BY company_key, metric, period_start, period_end
                              ORDER BY priority) AS rn_tag
    FROM facts
    WHERE rn_latest = 1
),
classified AS (
    SELECT b.company_key, b.metric, b.tag, b.period_start, b.period_end, b.val, b.accn, b.filed,
           b.first_val,
           CASE WHEN x.days BETWEEN  80 AND 100 THEN 1
                WHEN x.days BETWEEN 170 AND 190 THEN 2
                WHEN x.days BETWEEN 260 AND 285 THEN 3
                WHEN x.days BETWEEN 350 AND 380 THEN 4
           END AS n_quarters
    FROM best_tag AS b
    CROSS APPLY (SELECT DATEDIFF(day, b.period_start, b.period_end) AS days) AS x
    WHERE b.rn_tag = 1
)
SELECT company_key, metric, tag, period_start, period_end, val, accn, filed, first_val, n_quarters
FROM classified
WHERE n_quarters IS NOT NULL;
GO

CREATE OR ALTER VIEW core.v_metric_quarter
AS
WITH periods AS (
    -- Each period next to the previous one with the same start date (Q1 -> H1 -> 9M -> FY).
    SELECT company_key, metric, tag, period_start, period_end, val, accn, filed, first_val, n_quarters,
           LAG(n_quarters) OVER (PARTITION BY company_key, metric, period_start ORDER BY n_quarters, period_end) AS prev_n,
           LAG(period_end) OVER (PARTITION BY company_key, metric, period_start ORDER BY n_quarters, period_end) AS prev_end,
           LAG(val)        OVER (PARTITION BY company_key, metric, period_start ORDER BY n_quarters, period_end) AS prev_val,
           LAG(first_val)  OVER (PARTITION BY company_key, metric, period_start ORDER BY n_quarters, period_end) AS prev_first_val,
           LAG(accn)       OVER (PARTITION BY company_key, metric, period_start ORDER BY n_quarters, period_end) AS prev_accn
    FROM core.v_metric_period
),
quarter_values AS (
    -- direct:  reported as a 3-month period.
    -- derived: YTD minus the previous YTD with the same start date (H1 - Q1, 9M - H1, FY - 9M).
    -- mixed_restatement = 1 when exactly one side of a subtraction was restated by more than 1%: the
    -- two figures may be on different bases (Dell FY2021: full year restated without VMware, nine
    -- months not), so the quarter can be wrong. No date rule fixes every case; data quality reports these.
    SELECT company_key, metric, tag,
           CASE WHEN n_quarters = 1 THEN period_start ELSE DATEADD(day, 1, prev_end) END AS quarter_start,
           period_end AS quarter_end,
           CASE WHEN n_quarters = 1 THEN val ELSE val - prev_val END AS val,
           CAST(CASE n_quarters WHEN 1 THEN 'direct' WHEN 4 THEN 'fy_minus_9m' ELSE 'ytd_diff' END
                AS varchar(12)) AS method,
           CAST(CASE WHEN n_quarters > 1
                      AND (CASE WHEN ABS(val - first_val) > 0.01 * ABS(first_val) THEN 1 ELSE 0 END)
                       <> (CASE WHEN ABS(prev_val - prev_first_val) > 0.01 * ABS(prev_first_val) THEN 1 ELSE 0 END)
                     THEN 1 ELSE 0 END AS bit) AS mixed_restatement,
           accn AS source_accn, filed AS source_filed,
           CAST(CASE WHEN n_quarters > 1 THEN prev_accn END AS varchar(20)) AS minus_accn
    FROM periods
    WHERE n_quarters = 1
       OR prev_n = n_quarters - 1
),
labelled AS (
    SELECT q.*,
           YEAR(a.mid) * 10 + DATEPART(quarter, a.mid) AS date_key,
           CAST(YEAR(a.fy_anchor) + CASE WHEN MONTH(a.fy_anchor) > c.fiscal_year_end_month THEN 1 ELSE 0 END
                AS smallint) AS fiscal_year,
           CAST((MONTH(a.fy_anchor) - c.fiscal_year_end_month + 11) % 12 / 3 + 1 AS tinyint) AS fiscal_quarter
    FROM quarter_values AS q
    JOIN core.dim_company AS c ON c.company_key = q.company_key
    CROSS APPLY (SELECT
        -- calendar quarter: the one containing the quarter's midpoint (= most of its days)
        DATEADD(day, DATEDIFF(day, q.quarter_start, q.quarter_end) / 2, q.quarter_start) AS mid,
        -- fiscal labels: same "end - 15 days" rule as dim_company.fiscal_year_end_month
        DATEADD(day, -15, q.quarter_end) AS fy_anchor) AS a
),
ranked AS (
    -- One value per company / quarter / metric.
    -- Q4: full year - nine months beats a 3-month Q4 value. 10-K filings report audited annual
    --     figures; 3-month Q4 values come from an unaudited quarterly note and are sometimes tagged
    --     wrongly (Oracle FY2018-2022 tagged the full-year value as Q4).
    -- Q1-Q3: a directly reported 3-month value beats a YTD difference.
    SELECT l.*,
           ROW_NUMBER() OVER (PARTITION BY company_key, metric, date_key
                              ORDER BY CASE method WHEN 'fy_minus_9m' THEN 0 WHEN 'direct' THEN 1 ELSE 2 END,
                                       quarter_end DESC) AS rn
    FROM labelled AS l
)
SELECT company_key, date_key, fiscal_year, fiscal_quarter, metric, val AS value,
       method, mixed_restatement, tag, quarter_start, quarter_end, source_accn, source_filed, minus_accn
FROM ranked
WHERE rn = 1;
GO

-- Values in USD (base units); Power BI formats them as millions/billions.
IF OBJECT_ID(N'core.fact_financials', N'U') IS NULL
CREATE TABLE core.fact_financials (
    company_key             int            NOT NULL,
    date_key                int            NOT NULL,
    fiscal_year             smallint       NULL,
    fiscal_quarter          tinyint        NULL,
    quarter_end_date        date           NOT NULL,
    revenue                 decimal(19,2)  NULL,
    gross_profit            decimal(19,2)  NULL,
    gross_profit_is_derived bit            NOT NULL,     -- 1 = revenue - cost of revenue (GrossProfit not tagged)
    operating_income        decimal(19,2)  NULL,
    net_income              decimal(19,2)  NULL,
    operating_cash_flow     decimal(19,2)  NULL,
    capex                   decimal(19,2)  NULL,          -- positive = cash spent
    CONSTRAINT pk_fact_financials PRIMARY KEY (company_key, date_key),
    CONSTRAINT fk_fact_financials_company FOREIGN KEY (company_key) REFERENCES core.dim_company (company_key),
    CONSTRAINT fk_fact_financials_date FOREIGN KEY (date_key) REFERENCES core.dim_date (date_key)
);
GO
