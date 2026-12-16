-- 001: create the FinanceDW database.
-- Collation is set explicitly: the server default (Danish_Norwegian_CI_AS) treats "aa" as "å",
-- which breaks sorting and matching of ASCII identifiers such as tickers and XBRL tags.
-- Every script starts with USE so it can also be run as-is in SSMS.
USE master;
GO

IF DB_ID(N'FinanceDW') IS NULL
    CREATE DATABASE FinanceDW COLLATE Latin1_General_100_CI_AS;
GO

-- Fail loudly if the database already existed with another collation (e.g. created by hand).
IF CAST(DATABASEPROPERTYEX(N'FinanceDW', 'Collation') AS sysname) <> N'Latin1_General_100_CI_AS'
    THROW 50001, 'FinanceDW exists with an unexpected collation; expected Latin1_General_100_CI_AS.', 1;
GO

-- Dev/analytics database that can be rebuilt from source: no point-in-time restore needed.
ALTER DATABASE FinanceDW SET RECOVERY SIMPLE;
GO
