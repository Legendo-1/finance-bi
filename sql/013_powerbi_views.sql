-- 013: views read by Power BI (see docs/powerbi.md).
-- Power BI imports core.dim_date, core.fact_financials, core.fact_guidance and the dq.*_latest views
-- as they are; these two views add what the report needs on top, so Power BI applies no transformations.
USE FinanceDW;
GO

-- Company dimension with its segment name: dim_sector is folded in so the Power BI model is a plain
-- star (every fact table one step from each dimension).
CREATE OR ALTER VIEW core.v_pbi_company
AS
SELECT c.company_key,
       c.ticker,
       c.company_name,
       s.sector_name AS segment,
       c.cik,
       c.fiscal_year_end_month,
       -- CHOOSE instead of DATENAME: DATENAME depends on the session language
       CHOOSE(c.fiscal_year_end_month, 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
                                       'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec') AS fiscal_year_end,
       CONCAT('https://www.sec.gov/edgar/browse/?CIK=', c.cik) AS sec_filings_url
FROM core.dim_company AS c
JOIN core.dim_sector AS s ON s.sector_key = c.sector_key;
GO

-- Lineage of every quarterly value in core.fact_financials: which tag, which filing(s) and which
-- derivation (direct / ytd_diff / fy_minus_9m). Limited to the quarters in dim_date (2018 on).
-- Links open the filing's folder on EDGAR (accession number without dashes).
CREATE OR ALTER VIEW core.v_pbi_metric_lineage
AS
SELECT q.company_key,
       q.date_key,
       q.fiscal_year,
       q.fiscal_quarter,
       q.metric,
       q.value,
       q.method,
       q.mixed_restatement,
       q.tag,
       q.quarter_start,
       q.quarter_end,
       q.source_accn,
       q.source_filed,
       CONCAT('https://www.sec.gov/Archives/edgar/data/', c.cik, '/', REPLACE(q.source_accn, '-', ''), '/')
           AS source_url,
       q.minus_accn,
       CASE WHEN q.minus_accn IS NOT NULL
            THEN CONCAT('https://www.sec.gov/Archives/edgar/data/', c.cik, '/', REPLACE(q.minus_accn, '-', ''), '/')
       END AS minus_url
FROM core.v_metric_quarter AS q
JOIN core.dim_company AS c ON c.company_key = q.company_key
JOIN core.dim_date AS d ON d.date_key = q.date_key;
GO
