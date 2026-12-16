-- 004: staging tables. Data is stored as delivered by the source; cleaning happens in core.
USE FinanceDW;
GO

-- The selected companies: data/companies.csv (ticker, display name, sector) joined with
-- ticker -> CIK from SEC company_tickers.json. Replaced in full by every full extract.
IF OBJECT_ID(N'stg.company', N'U') IS NULL
CREATE TABLE stg.company (
    ticker        varchar(10)   NOT NULL,
    cik           int           NOT NULL,                 -- stored as int; zero-padded to 10 digits only in URLs
    company_name  nvarchar(100) NOT NULL,                 -- display name from companies.csv
    sec_name      nvarchar(200) NOT NULL,                 -- name as registered with the SEC
    sector        nvarchar(50)  NOT NULL,                 -- segment from companies.csv
    loaded_at     datetime2(0)  NOT NULL CONSTRAINT df_company_loaded_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT pk_company PRIMARY KEY (ticker)
);
GO

-- One row per XBRL fact from the SEC companyfacts API (us-gaap taxonomy), unchanged.
-- period_start is NULL for instant facts (balance sheet values at a point in time).
IF OBJECT_ID(N'stg.companyfacts', N'U') IS NULL
CREATE TABLE stg.companyfacts (
    fact_id      bigint IDENTITY(1,1) NOT NULL,
    cik          int            NOT NULL,
    taxonomy     varchar(20)    NOT NULL,                 -- 'us-gaap'
    tag          varchar(255)   NOT NULL,                 -- e.g. 'Revenues'
    unit         varchar(50)    NOT NULL,                 -- e.g. 'USD', 'USD/shares', 'shares'
    period_start date           NULL,
    period_end   date           NOT NULL,
    val          decimal(28,6)  NOT NULL,                 -- exact decimal, never float, for money
    accn         varchar(20)    NOT NULL,                 -- accession number of the filing that reported the fact
    fy           smallint       NULL,                     -- fiscal year/period of the FILING, not of the fact
    fp           varchar(4)     NULL,
    form         varchar(20)    NOT NULL,
    filed        date           NOT NULL,
    frame        varchar(20)    NULL,                     -- SEC calendar frame, e.g. CY2023Q2 (only on one fact per period)
    run_id       int            NOT NULL,
    loaded_at    datetime2(0)   NOT NULL CONSTRAINT df_companyfacts_loaded_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT pk_companyfacts PRIMARY KEY (fact_id)
);
GO

-- Natural key: a filing reports a given tag/unit/period once. Second guard (after etl.loaded_filing)
-- against loading the same filing twice.
IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE object_id = OBJECT_ID(N'stg.companyfacts') AND name = N'ux_companyfacts_natural_key')
CREATE UNIQUE INDEX ux_companyfacts_natural_key
    ON stg.companyfacts (cik, taxonomy, tag, unit, accn, period_end, period_start);
GO

-- Revenue guidance entered by hand from earnings releases (data/guidance_template.csv).
-- Replaced in full on every load. No key constraint on purpose: duplicates are reported by DQ checks.
IF OBJECT_ID(N'stg.guidance', N'U') IS NULL
CREATE TABLE stg.guidance (
    ticker             varchar(10)    NOT NULL,
    fiscal_year        smallint       NOT NULL,
    fiscal_quarter     tinyint        NOT NULL,
    revenue_low_musd   decimal(18,2)  NOT NULL,           -- millions of USD
    revenue_high_musd  decimal(18,2)  NOT NULL,
    issued_date        date           NULL,
    source_url         nvarchar(500)  NULL,
    loaded_at          datetime2(0)   NOT NULL CONSTRAINT df_guidance_loaded_at DEFAULT SYSUTCDATETIME()
);
GO
