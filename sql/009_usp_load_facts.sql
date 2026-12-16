-- 009: load the wide fact table, and the procedure that rebuilds the whole core layer.
USE FinanceDW;
GO

CREATE OR ALTER PROCEDURE core.usp_load_fact_financials
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    -- Materialise the view once; the pivot below reads it a single time.
    SELECT v.company_key, v.date_key, v.fiscal_year, v.fiscal_quarter, v.metric, v.value, v.quarter_end
    INTO #mq
    FROM core.v_metric_quarter AS v
    JOIN core.dim_date AS d ON d.date_key = v.date_key;      -- only quarters inside the date dimension

    BEGIN TRANSACTION;

    DELETE FROM core.fact_financials;   -- full rebuild: small table, always consistent with staging

    INSERT INTO core.fact_financials (company_key, date_key, fiscal_year, fiscal_quarter, quarter_end_date,
                                      revenue, gross_profit, gross_profit_is_derived, operating_income,
                                      net_income, operating_cash_flow, capex)
    SELECT p.company_key, p.date_key, p.fiscal_year, p.fiscal_quarter, p.quarter_end_date,
           p.revenue,
           COALESCE(p.gross_profit, p.revenue - p.cost_of_revenue),
           CASE WHEN p.gross_profit IS NULL AND p.revenue IS NOT NULL AND p.cost_of_revenue IS NOT NULL
                THEN 1 ELSE 0 END,
           p.operating_income, p.net_income, p.operating_cash_flow, p.capex
    FROM (
        SELECT company_key, date_key,
               MAX(fiscal_year)    AS fiscal_year,
               MAX(fiscal_quarter) AS fiscal_quarter,
               MAX(quarter_end)    AS quarter_end_date,
               MAX(CASE WHEN metric = 'revenue'             THEN value END) AS revenue,
               MAX(CASE WHEN metric = 'cost_of_revenue'     THEN value END) AS cost_of_revenue,
               MAX(CASE WHEN metric = 'gross_profit'        THEN value END) AS gross_profit,
               MAX(CASE WHEN metric = 'operating_income'    THEN value END) AS operating_income,
               MAX(CASE WHEN metric = 'net_income'          THEN value END) AS net_income,
               MAX(CASE WHEN metric = 'operating_cash_flow' THEN value END) AS operating_cash_flow,
               MAX(CASE WHEN metric = 'capex'               THEN value END) AS capex
        FROM #mq
        GROUP BY company_key, date_key
    ) AS p;

    COMMIT;

    DECLARE @msg nvarchar(200) = CONCAT('usp_load_fact_financials: ',
        (SELECT COUNT(*) FROM core.fact_financials), ' company-quarters');
    PRINT @msg;
END;
GO

-- Rebuild the core layer in ONE transaction: reports never see a half-loaded state, and facts are
-- removed before dimensions so a company dropped from companies.csv can be deleted (foreign keys).
CREATE OR ALTER PROCEDURE core.usp_load_core
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    DELETE FROM core.fact_financials;
    EXEC core.usp_load_dimensions;
    EXEC core.usp_load_fact_financials;
    COMMIT;
END;
GO
