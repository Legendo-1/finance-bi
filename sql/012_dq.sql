-- 012: data quality checks.
--   dq.check_results   one row per check per run: severity, description, number of findings
--   dq.check_findings  one row per finding (company / quarter / metric where it applies)
--   dq.usp_run_checks  runs all checks for a run_id (etl.etl_run_log) and stores the results
-- Results are kept per run (history); the *_latest views show the newest run for Power BI.
USE FinanceDW;
GO

IF OBJECT_ID(N'dq.check_results', N'U') IS NULL
CREATE TABLE dq.check_results (
    result_id      int IDENTITY(1,1) NOT NULL,
    run_id         int            NOT NULL,
    check_name     varchar(50)    NOT NULL,
    severity       varchar(10)    NOT NULL,
    description    nvarchar(300)  NOT NULL,
    affected_rows  int            NOT NULL,
    checked_at     datetime2(0)   NOT NULL CONSTRAINT df_check_results_checked_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT pk_check_results PRIMARY KEY (result_id),
    CONSTRAINT uq_check_results_run_check UNIQUE (run_id, check_name),
    CONSTRAINT fk_check_results_run FOREIGN KEY (run_id) REFERENCES etl.etl_run_log (run_id),
    CONSTRAINT ck_check_results_severity CHECK (severity IN ('error', 'warning', 'info'))
);
GO

-- company_key/date_key without foreign keys: findings are history and must not block the rebuild
-- of the dimensions. Keys are stable (company by CIK, date_key = year * 10 + quarter).
IF OBJECT_ID(N'dq.check_findings', N'U') IS NULL
CREATE TABLE dq.check_findings (
    finding_id   bigint IDENTITY(1,1) NOT NULL,
    run_id       int            NOT NULL,
    check_name   varchar(50)    NOT NULL,
    company_key  int            NULL,
    date_key     int            NULL,
    metric       varchar(30)    NULL,
    detail       nvarchar(400)  NOT NULL,
    CONSTRAINT pk_check_findings PRIMARY KEY (finding_id),
    CONSTRAINT fk_check_findings_run FOREIGN KEY (run_id) REFERENCES etl.etl_run_log (run_id)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'ix_check_findings_run'
               AND object_id = OBJECT_ID(N'dq.check_findings'))
CREATE INDEX ix_check_findings_run ON dq.check_findings (run_id, check_name);
GO

/*
Checks (severity: error = data is wrong and the pipeline run fails; warning = needs a look,
often a known limitation of the source; info = expected, shown for completeness):
  error    duplicate_fact              same fact twice in staging (natural key)
  error    duplicate_fiscal_quarter    two calendar quarters with the same fiscal label for a company
  error    fiscal_calendar_mismatch    fiscal label and calendar quarter disagree with the FY end month
  error    negative_revenue_or_capex   revenue or capex below zero (impossible for a quarter)
  error    guidance_invalid_range      guidance low > high, or not positive
  error    guidance_unknown_ticker     a row in data/guidance.csv for a ticker not in companies.csv
  warning  quarter_sum_vs_full_year    Q1-Q4 do not add up to the 10-K full year (> max(2 MUSD, 0.5%))
  warning  mixed_restatement           derived quarter where only one side of the subtraction was restated
  warning  margin_out_of_range         gross margin outside 0-100%, operating outside +-100%, net outside +-150%
  warning  missing_metric              a metric is empty for a company-quarter
  warning  missing_quarter             a gap in a company's quarterly series
  warning  stale_company               a company's latest quarter is 2+ quarters behind the newest
  warning  guidance_actual_missing     guidance for a quarter that should have been reported by now
  warning  guidance_duplicate          the same company and fiscal quarter entered more than once
  info     guidance_not_reported_yet   guidance for a quarter that has not been reported yet
*/
CREATE OR ALTER PROCEDURE dq.usp_run_checks
    @run_id int
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @today date = CAST(SYSUTCDATETIME() AS date);

    CREATE TABLE #check (
        check_name  varchar(50)   NOT NULL PRIMARY KEY,
        severity    varchar(10)   NOT NULL,
        description nvarchar(300) NOT NULL);

    INSERT INTO #check (check_name, severity, description) VALUES
        ('duplicate_fact',            'error',   N'Same fact (company, tag, unit, filing, period) more than once in staging'),
        ('duplicate_fiscal_quarter',  'error',   N'Two calendar quarters carry the same fiscal year and quarter for a company'),
        ('fiscal_calendar_mismatch',  'error',   N'Calendar quarter differs from the one implied by the fiscal label and fiscal year end month'),
        ('negative_revenue_or_capex', 'error',   N'Revenue or capex below zero'),
        ('guidance_invalid_range',    'error',   N'Guidance low is above high, or not positive'),
        ('guidance_unknown_ticker',   'error',   N'Row in data/guidance.csv for a ticker that is not in data/companies.csv (not loaded)'),
        ('quarter_sum_vs_full_year',  'warning', N'Q1-Q4 differ from the 10-K full year by more than max(2 MUSD, 0.5%)'),
        ('mixed_restatement',         'warning', N'Derived quarter where only one side of the YTD subtraction was restated (>1%): may mix two bases'),
        ('margin_out_of_range',       'warning', N'Gross margin outside 0..100%, operating margin outside -100..100% or net margin outside -150..150%'),
        ('missing_metric',            'warning', N'Metric empty for a company-quarter'),
        ('missing_quarter',           'warning', N'Gap in a company''s quarterly series'),
        ('stale_company',             'warning', N'Company''s latest quarter is two or more quarters behind the newest in the data'),
        ('guidance_actual_missing',   'warning', N'Guidance for a quarter that ended more than 75 days ago has no reported revenue'),
        ('guidance_duplicate',        'warning', N'Same company and fiscal quarter entered more than once in data/guidance.csv; the latest issued is used'),
        ('guidance_not_reported_yet', 'info',    N'Guidance for a quarter that is not reported yet');

    CREATE TABLE #finding (
        check_name  varchar(50)   NOT NULL,
        company_key int           NULL,
        date_key    int           NULL,
        metric      varchar(30)   NULL,
        detail      nvarchar(400) NOT NULL);

    ------------------------------------------------------------ errors
    INSERT INTO #finding (check_name, company_key, detail)
    SELECT 'duplicate_fact', c.company_key,
           CONCAT(f.tag, ' ', f.period_start, '..', f.period_end, ' in ', f.accn, ': ', COUNT(*), ' rows')
    FROM stg.companyfacts AS f
    LEFT JOIN core.dim_company AS c ON c.cik = f.cik
    GROUP BY c.company_key, f.cik, f.taxonomy, f.tag, f.unit, f.accn, f.period_start, f.period_end
    HAVING COUNT(*) > 1;

    INSERT INTO #finding (check_name, company_key, detail)
    SELECT 'duplicate_fiscal_quarter', company_key,
           CONCAT('FY', fiscal_year, ' Q', fiscal_quarter, ' appears in ', COUNT(*), ' calendar quarters')
    FROM core.fact_financials
    GROUP BY company_key, fiscal_year, fiscal_quarter
    HAVING COUNT(*) > 1;

    INSERT INTO #finding (check_name, company_key, date_key, detail)
    SELECT 'fiscal_calendar_mismatch', f.company_key, f.date_key,
           CONCAT('FY', f.fiscal_year, ' Q', f.fiscal_quarter, ' is in calendar ', f.date_key / 10, ' Q', f.date_key % 10,
                  ', expected ', x.expected_key / 10, ' Q', x.expected_key % 10)
    FROM core.fact_financials AS f
    JOIN core.dim_company AS c ON c.company_key = f.company_key
    CROSS APPLY (SELECT (c.fiscal_year_end_month + 3 * f.fiscal_quarter - 1) % 12 + 1 AS end_month) AS e
    CROSS APPLY (SELECT DATEADD(month, -1, DATEFROMPARTS(
                     f.fiscal_year - CASE WHEN e.end_month > c.fiscal_year_end_month THEN 1 ELSE 0 END,
                     e.end_month, 15)) AS mid) AS m
    CROSS APPLY (SELECT YEAR(m.mid) * 10 + DATEPART(quarter, m.mid) AS expected_key) AS x
    WHERE f.date_key <> x.expected_key;

    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT 'negative_revenue_or_capex', f.company_key, f.date_key, v.metric,
           CONCAT(v.metric, ' = ', CAST(v.value / 1e6 AS decimal(19,1)), ' MUSD (FY', f.fiscal_year, ' Q', f.fiscal_quarter, ')')
    FROM core.fact_financials AS f
    CROSS APPLY (VALUES ('revenue', f.revenue), ('capex', f.capex)) AS v (metric, value)
    WHERE v.value < 0;

    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT 'guidance_invalid_range', company_key, date_key, 'revenue',
           CONCAT('FY', fiscal_year, ' Q', fiscal_quarter, ': low ', CAST(revenue_low / 1e6 AS decimal(19,1)),
                  ', high ', CAST(revenue_high / 1e6 AS decimal(19,1)), ' MUSD')
    FROM core.fact_guidance
    WHERE revenue_low > revenue_high OR revenue_low <= 0;

    INSERT INTO #finding (check_name, metric, detail)
    SELECT 'guidance_unknown_ticker', 'revenue',
           CONCAT(g.ticker, ' FY', g.fiscal_year, ' Q', g.fiscal_quarter, ' (issued ', g.issued_date, ')')
    FROM stg.guidance AS g
    WHERE NOT EXISTS (SELECT 1 FROM core.dim_company AS c WHERE c.ticker = g.ticker);

    ------------------------------------------------------------ warnings
    -- Read the views once (each is a multi-step query over all staging facts).
    SELECT v.company_key, v.date_key, v.fiscal_year, v.fiscal_quarter, v.metric, v.value, v.method,
           v.mixed_restatement, v.source_accn, v.minus_accn
    INTO #quarter
    FROM core.v_metric_quarter AS v
    JOIN core.dim_date AS d ON d.date_key = v.date_key;      -- quarters inside the date dimension

    SELECT company_key, metric, period_end, val
    INTO #full_year_period
    FROM core.v_metric_period
    WHERE n_quarters = 4;

    -- Full-year periods: the 10-K year (ends in the fiscal year end month). Excludes trailing
    -- twelve-month figures that some companies (Amazon) also report in their 10-Qs.
    WITH full_year AS (
        SELECT p.company_key, p.metric, p.val,
               YEAR(a.anchor) + CASE WHEN MONTH(a.anchor) > c.fiscal_year_end_month THEN 1 ELSE 0 END AS fiscal_year
        FROM #full_year_period AS p
        JOIN core.dim_company AS c ON c.company_key = p.company_key
        CROSS APPLY (SELECT DATEADD(day, -15, p.period_end) AS anchor) AS a
        WHERE MONTH(a.anchor) = c.fiscal_year_end_month
    ),
    quarter_sum AS (
        SELECT v.company_key, v.metric, v.fiscal_year, SUM(v.value) AS sum_quarters, MAX(v.date_key) AS last_key
        FROM #quarter AS v
        GROUP BY v.company_key, v.metric, v.fiscal_year
        HAVING COUNT(*) = 4
    )
    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT 'quarter_sum_vs_full_year', q.company_key, q.last_key, q.metric,
           CONCAT('FY', q.fiscal_year, ' ', q.metric, ': quarters ', CAST(q.sum_quarters / 1e6 AS decimal(19,1)),
                  ' vs full year ', CAST(y.val / 1e6 AS decimal(19,1)), ' MUSD (diff ',
                  CAST((q.sum_quarters - y.val) / 1e6 AS decimal(19,1)), ')')
    FROM quarter_sum AS q
    JOIN full_year AS y ON y.company_key = q.company_key AND y.metric = q.metric AND y.fiscal_year = q.fiscal_year
    WHERE ABS(q.sum_quarters - y.val) > CASE WHEN 0.005 * ABS(y.val) > 2000000 THEN 0.005 * ABS(y.val) ELSE 2000000 END;

    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT 'mixed_restatement', v.company_key, v.date_key, v.metric,
           CONCAT('FY', v.fiscal_year, ' Q', v.fiscal_quarter, ' ', v.metric, ' = ', CAST(v.value / 1e6 AS decimal(19,1)),
                  ' MUSD (', v.method, ' of ', v.source_accn, ' minus ', v.minus_accn, '): check against the earnings release')
    FROM #quarter AS v
    WHERE v.mixed_restatement = 1;

    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT 'margin_out_of_range', f.company_key, f.date_key, m.metric,
           CONCAT('FY', f.fiscal_year, ' Q', f.fiscal_quarter, ' ', m.metric, ' = ', CAST(100 * m.margin AS decimal(9,1)), '%')
    FROM core.fact_financials AS f
    CROSS APPLY (VALUES
        ('gross_margin',     f.gross_profit     / NULLIF(f.revenue, 0), 0.0, 1.0),
        ('operating_margin', f.operating_income / NULLIF(f.revenue, 0), -1.0, 1.0),
        ('net_margin',       f.net_income       / NULLIF(f.revenue, 0), -1.5, 1.5)) AS m (metric, margin, low, high)
    WHERE f.revenue > 0
      AND (m.margin < m.low OR m.margin > m.high);

    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT 'missing_metric', f.company_key, f.date_key, m.metric,
           CONCAT('FY', f.fiscal_year, ' Q', f.fiscal_quarter, ': no ', m.metric)
    FROM core.fact_financials AS f
    CROSS APPLY (VALUES
        ('revenue', f.revenue), ('gross_profit', f.gross_profit), ('operating_income', f.operating_income),
        ('net_income', f.net_income), ('operating_cash_flow', f.operating_cash_flow), ('capex', f.capex)
    ) AS m (metric, value)
    WHERE m.value IS NULL;

    WITH span AS (
        SELECT f.company_key, MIN(d.quarter_seq) AS first_seq, MAX(d.quarter_seq) AS last_seq
        FROM core.fact_financials AS f
        JOIN core.dim_date AS d ON d.date_key = f.date_key
        GROUP BY f.company_key
    )
    INSERT INTO #finding (check_name, company_key, date_key, detail)
    SELECT 'missing_quarter', s.company_key, d.date_key, CONCAT('No data for ', d.quarter_label)
    FROM span AS s
    JOIN core.dim_date AS d ON d.quarter_seq BETWEEN s.first_seq AND s.last_seq
    WHERE NOT EXISTS (SELECT 1 FROM core.fact_financials AS f
                      WHERE f.company_key = s.company_key AND f.date_key = d.date_key);

    WITH latest AS (
        SELECT f.company_key, MAX(d.quarter_seq) AS last_seq, MAX(d.date_key) AS last_key
        FROM core.fact_financials AS f
        JOIN core.dim_date AS d ON d.date_key = f.date_key
        GROUP BY f.company_key
    )
    INSERT INTO #finding (check_name, company_key, date_key, detail)
    SELECT 'stale_company', l.company_key, l.last_key,
           CONCAT('Latest quarter ', l.last_key / 10, ' Q', l.last_key % 10, ', newest in data ',
                  x.max_key / 10, ' Q', x.max_key % 10)
    FROM latest AS l
    CROSS JOIN (SELECT MAX(last_seq) AS max_seq, MAX(last_key) AS max_key FROM latest) AS x
    WHERE l.last_seq <= x.max_seq - 2;

    INSERT INTO #finding (check_name, company_key, date_key, metric, detail)
    SELECT CASE WHEN DATEADD(day, 75, d.quarter_end_date) < @today
                THEN 'guidance_actual_missing' ELSE 'guidance_not_reported_yet' END,
           g.company_key, g.date_key, 'revenue',
           CONCAT('FY', g.fiscal_year, ' Q', g.fiscal_quarter, ' (', d.quarter_label, '): guidance ',
                  CAST(g.revenue_low / 1e6 AS decimal(19,1)), '-', CAST(g.revenue_high / 1e6 AS decimal(19,1)),
                  ' MUSD, no reported revenue')
    FROM core.fact_guidance AS g
    JOIN core.dim_date AS d ON d.date_key = g.date_key
    LEFT JOIN core.fact_financials AS f ON f.company_key = g.company_key AND f.date_key = g.date_key
    WHERE f.revenue IS NULL;

    INSERT INTO #finding (check_name, company_key, metric, detail)
    SELECT 'guidance_duplicate', c.company_key, 'revenue',
           CONCAT(g.ticker, ' FY', g.fiscal_year, ' Q', g.fiscal_quarter, ': ', COUNT(*), ' rows')
    FROM stg.guidance AS g
    JOIN core.dim_company AS c ON c.ticker = g.ticker
    GROUP BY c.company_key, g.ticker, g.fiscal_year, g.fiscal_quarter
    HAVING COUNT(*) > 1;

    ------------------------------------------------------------ store
    BEGIN TRANSACTION;

    INSERT INTO dq.check_results (run_id, check_name, severity, description, affected_rows)
    SELECT @run_id, c.check_name, c.severity, c.description,
           (SELECT COUNT(*) FROM #finding AS f WHERE f.check_name = c.check_name)
    FROM #check AS c;

    INSERT INTO dq.check_findings (run_id, check_name, company_key, date_key, metric, detail)
    SELECT @run_id, check_name, company_key, date_key, metric, detail
    FROM #finding;

    COMMIT;

    -- Summary for the caller (python -m pipeline dq): failed checks first.
    SELECT check_name, severity, affected_rows
    FROM dq.check_results
    WHERE run_id = @run_id
    ORDER BY CASE WHEN affected_rows = 0 THEN 1 ELSE 0 END,
             CASE severity WHEN 'error' THEN 0 WHEN 'warning' THEN 1 ELSE 2 END, check_name;
END;
GO

-- Newest run only, for Power BI. status: passed = no findings; otherwise the check's severity.
CREATE OR ALTER VIEW dq.v_check_results_latest
AS
SELECT r.run_id, r.check_name, r.severity, r.description, r.affected_rows,
       CASE WHEN r.affected_rows = 0 THEN 'passed' ELSE r.severity END AS status,
       r.checked_at
FROM dq.check_results AS r
WHERE r.run_id = (SELECT MAX(run_id) FROM dq.check_results);
GO

CREATE OR ALTER VIEW dq.v_check_findings_latest
AS
SELECT f.run_id, f.check_name, r.severity, f.company_key, f.date_key, f.metric, f.detail
FROM dq.check_findings AS f
JOIN dq.check_results AS r ON r.run_id = f.run_id AND r.check_name = f.check_name
WHERE f.run_id = (SELECT MAX(run_id) FROM dq.check_results);
GO
