-- 011: rebuild the whole core layer in ONE transaction.
-- Reports never see a half-loaded state, and facts are deleted before dimensions so a company
-- dropped from companies.csv can be deleted despite the foreign keys.
USE FinanceDW;
GO

CREATE OR ALTER PROCEDURE core.usp_load_core
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRANSACTION;
    DELETE FROM core.fact_guidance;
    DELETE FROM core.fact_financials;
    EXEC core.usp_load_dimensions;
    EXEC core.usp_load_fact_financials;
    EXEC core.usp_load_fact_guidance;
    COMMIT;
END;
GO
