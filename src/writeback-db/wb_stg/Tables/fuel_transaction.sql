-- Staging for one writeback run: the LAST change per key from the Bronze change data feed (pre-images dropped).
-- Written by nb_writeback_bronze_to_sql (Spark connector: overwrite + truncate, so this definition and its
-- permissions survive) or by pl_writeback_copy (Copy activity, pre-copy TRUNCATE).
-- All columns are NULLable on purpose: the Spark connector's strict schema check compares nullability.
-- Kept after a run for inspection; the MERGE ignores rows at or below the watermark, so a replay is a no-op.
CREATE TABLE [wb_stg].[fuel_transaction]
(
    [transaction_id]     varchar(20)   NULL,
    [card_number_masked] varchar(19)   NULL,
    [vehicle_id]         varchar(12)   NULL,
    [driver_id]          varchar(12)   NULL,
    [merchant_id]        varchar(12)   NULL,
    [txn_ts]             datetime2(6)  NULL,
    [gallons]            decimal(10,3) NULL,
    [unit_price]         decimal(10,4) NULL,
    [amount]             decimal(12,2) NULL,
    [odometer]           bigint        NULL,
    [product]            varchar(20)   NULL,
    [is_deleted]         bit           NULL,
    [_change_type]       varchar(20)   NULL,
    [_bronze_version]    bigint        NULL,
    [_commit_ts]         datetime2(6)  NULL
);
GO
