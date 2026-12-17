-- 006: which XBRL tags feed which metric. This script is the source of truth for the mapping:
-- every run replaces the table contents with the rows below.
--
-- priority: for a company and period, the tag with the lowest priority number that has a value wins.
-- Companies switch tags over time (e.g. NVDA used RevenueFromContract... until 2022, then Revenues);
-- where both tags exist for the same period the values were checked to be identical.
USE FinanceDW;
GO

IF OBJECT_ID(N'core.tag_mapping', N'U') IS NULL
CREATE TABLE core.tag_mapping (
    metric    varchar(30)   NOT NULL,
    tag       varchar(255)  NOT NULL,
    priority  tinyint       NOT NULL,
    note      nvarchar(200) NULL,
    CONSTRAINT pk_tag_mapping PRIMARY KEY (metric, tag),
    CONSTRAINT uq_tag_mapping_priority UNIQUE (metric, priority)
);
GO

SET XACT_ABORT ON;
BEGIN TRANSACTION;

DELETE FROM core.tag_mapping;

INSERT INTO core.tag_mapping (metric, tag, priority, note) VALUES
    ('revenue',             'RevenueFromContractWithCustomerExcludingAssessedTax', 1, N'ASC 606 revenue tag (2018+)'),
    ('revenue',             'Revenues',                                            2, N'Equal to the ASC 606 tag where both exist'),
    ('revenue',             'SalesRevenueNet',                                     3, N'Pre-2018 tag'),
    ('cost_of_revenue',     'CostOfRevenue',                                       1, N'Helper: gross profit = revenue - cost of revenue'),
    ('cost_of_revenue',     'CostOfGoodsAndServicesSold',                          2, N'Helper; equal to CostOfRevenue where both exist'),
    ('gross_profit',        'GrossProfit',                                         1, N'If not tagged, derived from revenue - cost of revenue'),
    ('operating_income',    'OperatingIncomeLoss',                                 1, NULL),
    ('net_income',          'NetIncomeLoss',                                       1, N'Attributable to the parent (excl. non-controlling interests)'),
    ('operating_cash_flow', 'NetCashProvidedByUsedInOperatingActivities',          1, N'Total incl. discontinued operations; reported YTD only'),
    ('operating_cash_flow', 'NetCashProvidedByUsedInOperatingActivitiesContinuingOperations', 2, N'Used by INTC in its 2018 10-Qs'),
    ('capex',               'PaymentsToAcquirePropertyPlantAndEquipment',          1, N'Positive number (cash outflow); reported YTD only'),
    ('capex',               'PaymentsToAcquireProductiveAssets',                   2, N'Used by AMZN, HPE, NVDA, QCOM');

COMMIT;
GO
