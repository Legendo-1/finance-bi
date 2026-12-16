-- 010: revenue guidance fact.
USE FinanceDW;
GO

-- One row per company and fiscal quarter the guidance is FOR (not the quarter it was issued in).
-- Values in USD (base units), like core.fact_financials, so actual vs guidance needs no conversion.
IF OBJECT_ID(N'core.fact_guidance', N'U') IS NULL
CREATE TABLE core.fact_guidance (
    company_key     int            NOT NULL,
    fiscal_year     smallint       NOT NULL,
    fiscal_quarter  tinyint        NOT NULL,
    date_key        int            NOT NULL,     -- calendar quarter, same rule as core.v_metric_quarter
    revenue_low     decimal(19,2)  NOT NULL,
    revenue_high    decimal(19,2)  NOT NULL,
    revenue_mid     decimal(19,2)  NOT NULL,
    issued_date     date           NULL,
    source_url      nvarchar(500)  NULL,
    CONSTRAINT pk_fact_guidance PRIMARY KEY (company_key, fiscal_year, fiscal_quarter),
    CONSTRAINT fk_fact_guidance_company FOREIGN KEY (company_key) REFERENCES core.dim_company (company_key),
    CONSTRAINT fk_fact_guidance_date FOREIGN KEY (date_key) REFERENCES core.dim_date (date_key),
    CONSTRAINT ck_fact_guidance_quarter CHECK (fiscal_quarter BETWEEN 1 AND 4)
);
GO

/*
Fiscal quarter -> calendar quarter, also for future quarters that have no reported facts yet:
  end month of the fiscal quarter = (FY end month + 3 * fiscal quarter - 1) % 12 + 1,
  in the previous calendar year if that month is after the FY end month;
  its midpoint lies about one month earlier, so the calendar quarter is that of (end month - 1).
This gives the same quarter as the midpoint rule in core.v_metric_quarter (checked for every
reported company-quarter; the DQ checks keep verifying it).
*/
CREATE OR ALTER PROCEDURE core.usp_load_fact_guidance
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;

    DELETE FROM core.fact_guidance;

    WITH src AS (
        SELECT c.company_key, c.fiscal_year_end_month AS fy_m, g.fiscal_year, g.fiscal_quarter,
               g.revenue_low_musd, g.revenue_high_musd, g.issued_date, g.source_url,
               -- if a quarter is entered twice, the most recently issued guidance wins (DQ reports duplicates)
               ROW_NUMBER() OVER (PARTITION BY c.company_key, g.fiscal_year, g.fiscal_quarter
                                  ORDER BY g.issued_date DESC) AS rn
        FROM stg.guidance AS g
        JOIN core.dim_company AS c ON c.ticker = g.ticker          -- unknown tickers: reported by DQ
        WHERE g.fiscal_quarter BETWEEN 1 AND 4
          AND c.fiscal_year_end_month IS NOT NULL
    ),
    keyed AS (
        SELECT s.*,
               DATEADD(month, -1, DATEFROMPARTS(
                   s.fiscal_year - CASE WHEN e.end_month > s.fy_m THEN 1 ELSE 0 END, e.end_month, 15)) AS mid
        FROM src AS s
        CROSS APPLY (SELECT (s.fy_m + 3 * s.fiscal_quarter - 1) % 12 + 1 AS end_month) AS e
        WHERE s.rn = 1
    )
    INSERT INTO core.fact_guidance (company_key, fiscal_year, fiscal_quarter, date_key,
                                    revenue_low, revenue_high, revenue_mid, issued_date, source_url)
    SELECT k.company_key, k.fiscal_year, k.fiscal_quarter, d.date_key,
           k.revenue_low_musd * 1000000, k.revenue_high_musd * 1000000,
           (k.revenue_low_musd + k.revenue_high_musd) / 2 * 1000000,
           k.issued_date, k.source_url
    FROM keyed AS k
    JOIN core.dim_date AS d ON d.date_key = YEAR(k.mid) * 10 + DATEPART(quarter, k.mid);

    COMMIT;

    DECLARE @msg nvarchar(200) = CONCAT('usp_load_fact_guidance: ',
        (SELECT COUNT(*) FROM core.fact_guidance), ' of ', (SELECT COUNT(*) FROM stg.guidance), ' guidance rows');
    PRINT @msg;
END;
GO
