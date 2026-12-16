-- 002: schemas = layers of the warehouse.
--   stg  raw data as delivered by the source (SEC JSON, guidance CSV)
--   core cleaned dimensions and facts used by Power BI
--   dq   data quality checks and their results
--   etl  pipeline bookkeeping (run log, loaded filings)
USE FinanceDW;
GO

-- CREATE SCHEMA must be the only statement in its batch, hence dynamic SQL inside IF.
IF SCHEMA_ID(N'stg')  IS NULL EXEC (N'CREATE SCHEMA stg');
IF SCHEMA_ID(N'core') IS NULL EXEC (N'CREATE SCHEMA core');
IF SCHEMA_ID(N'dq')   IS NULL EXEC (N'CREATE SCHEMA dq');
IF SCHEMA_ID(N'etl')  IS NULL EXEC (N'CREATE SCHEMA etl');
GO
