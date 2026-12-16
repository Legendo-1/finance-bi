-- 005: dimension tables in the core (reporting) layer.
USE FinanceDW;
GO

-- Segments within technology (Semiconductors, Software, ...), from data/companies.csv.
IF OBJECT_ID(N'core.dim_sector', N'U') IS NULL
CREATE TABLE core.dim_sector (
    sector_key   int IDENTITY(1,1) NOT NULL,
    sector_name  nvarchar(50)      NOT NULL,
    CONSTRAINT pk_dim_sector PRIMARY KEY (sector_key),
    CONSTRAINT uq_dim_sector_name UNIQUE (sector_name)
);
GO

-- One row per company. Business key is the CIK: it never changes, while tickers can (FB -> META).
IF OBJECT_ID(N'core.dim_company', N'U') IS NULL
CREATE TABLE core.dim_company (
    company_key            int IDENTITY(1,1) NOT NULL,
    cik                    int           NOT NULL,
    ticker                 varchar(10)   NOT NULL,
    company_name           nvarchar(100) NOT NULL,
    sec_name               nvarchar(200) NOT NULL,
    sector_key             int           NOT NULL,
    fiscal_year_end_month  tinyint       NULL,        -- 1-12, derived from the latest 10-K; NULL if none yet
    CONSTRAINT pk_dim_company PRIMARY KEY (company_key),
    CONSTRAINT uq_dim_company_cik UNIQUE (cik),
    CONSTRAINT uq_dim_company_ticker UNIQUE (ticker),
    CONSTRAINT fk_dim_company_sector FOREIGN KEY (sector_key) REFERENCES core.dim_sector (sector_key),
    CONSTRAINT ck_dim_company_fy_month CHECK (fiscal_year_end_month BETWEEN 1 AND 12)
);
GO

-- Calendar quarters: the common time axis for all companies, whatever their fiscal year.
-- date_key = year * 10 + quarter (20243 = 2024 Q3).
-- quarter_seq = year * 4 + quarter - 1: consecutive integers, so "same quarter last year" is
-- quarter_seq - 4 and "last four quarters" is quarter_seq - 3 .. quarter_seq (used in DAX).
IF OBJECT_ID(N'core.dim_date', N'U') IS NULL
CREATE TABLE core.dim_date (
    date_key            int       NOT NULL,
    calendar_year       smallint  NOT NULL,
    calendar_quarter    tinyint   NOT NULL,
    quarter_label       char(7)   NOT NULL,           -- '2024 Q3'
    quarter_start_date  date      NOT NULL,
    quarter_end_date    date      NOT NULL,
    quarter_seq         int       NOT NULL,
    CONSTRAINT pk_dim_date PRIMARY KEY (date_key),
    CONSTRAINT uq_dim_date_seq UNIQUE (quarter_seq),
    CONSTRAINT ck_dim_date_quarter CHECK (calendar_quarter BETWEEN 1 AND 4)
);
GO
