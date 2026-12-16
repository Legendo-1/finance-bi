-- 007: load core dimensions from staging (stg.company = companies.csv + SEC CIK/name).
USE FinanceDW;
GO

CREATE OR ALTER PROCEDURE core.usp_load_dimensions
    @first_year smallint = 2018,
    @last_year  smallint = 2027
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;   -- any error rolls back the whole transaction

    BEGIN TRANSACTION;

    ---------------------------------------------------------------- sectors
    INSERT INTO core.dim_sector (sector_name)
    SELECT DISTINCT c.sector
    FROM stg.company AS c
    WHERE NOT EXISTS (SELECT 1 FROM core.dim_sector AS d WHERE d.sector_name = c.sector);

    ---------------------------------------------------------------- companies
    -- Fiscal year end = end date of the latest annual period in the company's latest 10-K.
    -- Month is taken 15 days earlier so 52/53-week years that end in the first days of a month
    -- (e.g. Dell: Feb 2) count as the previous month (Jan) -- same rule as the fiscal labels in core.v_metric_quarter.
    WITH latest_10k AS (
        SELECT cik, accn,
               ROW_NUMBER() OVER (PARTITION BY cik ORDER BY filed DESC, accn DESC) AS rn
        FROM etl.loaded_filing
        WHERE form = '10-K'
    ),
    fy_end AS (
        SELECT f.cik, MAX(f.period_end) AS fy_end_date
        FROM stg.companyfacts AS f
        JOIN latest_10k AS l ON l.cik = f.cik AND l.accn = f.accn AND l.rn = 1
        WHERE DATEDIFF(day, f.period_start, f.period_end) BETWEEN 350 AND 380
        GROUP BY f.cik
    )
    SELECT c.cik, c.ticker, c.company_name, c.sec_name, s.sector_key,
           CAST(MONTH(DATEADD(day, -15, fe.fy_end_date)) AS tinyint) AS fiscal_year_end_month
    INTO #src
    FROM stg.company AS c
    JOIN core.dim_sector AS s ON s.sector_name = c.sector
    LEFT JOIN fy_end AS fe ON fe.cik = c.cik;

    UPDATE d
    SET ticker = s.ticker,
        company_name = s.company_name,
        sec_name = s.sec_name,
        sector_key = s.sector_key,
        fiscal_year_end_month = s.fiscal_year_end_month
    FROM core.dim_company AS d
    JOIN #src AS s ON s.cik = d.cik;

    INSERT INTO core.dim_company (cik, ticker, company_name, sec_name, sector_key, fiscal_year_end_month)
    SELECT s.cik, s.ticker, s.company_name, s.sec_name, s.sector_key, s.fiscal_year_end_month
    FROM #src AS s
    WHERE NOT EXISTS (SELECT 1 FROM core.dim_company AS d WHERE d.cik = s.cik);

    -- Companies removed from companies.csv. Facts referencing them must be deleted first
    -- (the fact load runs after this procedure and rebuilds the facts anyway).
    DELETE d
    FROM core.dim_company AS d
    WHERE NOT EXISTS (SELECT 1 FROM #src AS s WHERE s.cik = d.cik);

    DELETE s
    FROM core.dim_sector AS s
    WHERE NOT EXISTS (SELECT 1 FROM core.dim_company AS d WHERE d.sector_key = s.sector_key);

    ---------------------------------------------------------------- calendar quarters
    WITH years AS (
        SELECT CAST(@first_year AS int) AS yr   -- same type as yr + 1 in the recursive part
        UNION ALL
        SELECT yr + 1 FROM years WHERE yr < @last_year
    ),
    quarters AS (
        SELECT y.yr, q.qtr
        FROM years AS y
        CROSS JOIN (VALUES (1), (2), (3), (4)) AS q (qtr)
    )
    INSERT INTO core.dim_date (date_key, calendar_year, calendar_quarter, quarter_label,
                               quarter_start_date, quarter_end_date, quarter_seq)
    SELECT yr * 10 + qtr,
           yr,
           qtr,
           CONCAT(yr, ' Q', qtr),
           DATEFROMPARTS(yr, qtr * 3 - 2, 1),
           EOMONTH(DATEFROMPARTS(yr, qtr * 3, 1)),
           yr * 4 + qtr - 1
    FROM quarters
    WHERE NOT EXISTS (SELECT 1 FROM core.dim_date AS d WHERE d.date_key = yr * 10 + qtr);

    COMMIT;

    DECLARE @msg nvarchar(200) = CONCAT(
        'usp_load_dimensions: ', (SELECT COUNT(*) FROM core.dim_sector), ' sectors, ',
        (SELECT COUNT(*) FROM core.dim_company), ' companies, ',
        (SELECT COUNT(*) FROM core.dim_date), ' quarters');
    PRINT @msg;
END;
GO
