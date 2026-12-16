-- 003: pipeline bookkeeping tables.
USE FinanceDW;
GO

-- One row per pipeline run (extract or full run). Written by Python at start and end of a run.
IF OBJECT_ID(N'etl.etl_run_log', N'U') IS NULL
CREATE TABLE etl.etl_run_log (
    run_id       int IDENTITY(1,1) NOT NULL,
    run_type     varchar(30)    NOT NULL,                 -- 'extract', 'run', ...
    started_at   datetime2(0)   NOT NULL CONSTRAINT df_etl_run_log_started_at DEFAULT SYSUTCDATETIME(),
    ended_at     datetime2(0)   NULL,
    status       varchar(10)    NOT NULL CONSTRAINT df_etl_run_log_status DEFAULT 'running',
    rows_loaded  int            NULL,
    message      nvarchar(4000) NULL,
    CONSTRAINT pk_etl_run_log PRIMARY KEY (run_id),
    CONSTRAINT ck_etl_run_log_status CHECK (status IN ('running', 'success', 'failed'))
);
GO

-- One row per SEC filing (accession number) whose facts are already in stg.companyfacts.
-- Incremental extract: facts from accession numbers listed here are skipped on the next run.
IF OBJECT_ID(N'etl.loaded_filing', N'U') IS NULL
CREATE TABLE etl.loaded_filing (
    cik        int          NOT NULL,
    accn       varchar(20)  NOT NULL,                     -- e.g. 0000320193-24-000123
    form       varchar(20)  NULL,                         -- 10-Q, 10-K, 10-K/A, ...
    filed      date         NULL,
    fact_count int          NOT NULL,
    run_id     int          NOT NULL,
    loaded_at  datetime2(0) NOT NULL CONSTRAINT df_loaded_filing_loaded_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT pk_loaded_filing PRIMARY KEY (cik, accn),
    CONSTRAINT fk_loaded_filing_run FOREIGN KEY (run_id) REFERENCES etl.etl_run_log (run_id)
);
GO
