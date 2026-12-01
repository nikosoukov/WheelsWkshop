-- Writeback copy of lh_bronze.dbo.fuel_transaction (synthetic demo data).
-- One row per transaction_id. Deletes in Bronze are SOFT deletes here (is_deleted = 1, deleted_at_utc).
-- row_hash = SHA2_256 of the canonical business columns (see wb.usp_merge_fuel_transaction); an update is
-- applied only when the hash or the delete flag changes, so replays are no-ops.
CREATE TABLE [wb].[fuel_transaction]
(
    [transaction_id]     varchar(20)   NOT NULL,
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
    [is_deleted]         bit           NOT NULL CONSTRAINT [DF_wb_fuel_transaction_is_deleted] DEFAULT (0),
    [deleted_at_utc]     datetime2(6)  NULL,
    [_bronze_version]    bigint        NOT NULL,
    [_loaded_at_utc]     datetime2(6)  NOT NULL CONSTRAINT [DF_wb_fuel_transaction_loaded] DEFAULT (SYSUTCDATETIME()),
    [row_hash]           binary(32)    NOT NULL,
    [_run_id]            varchar(64)   NOT NULL,
    CONSTRAINT [PK_wb_fuel_transaction] PRIMARY KEY CLUSTERED ([transaction_id])
);
GO
CREATE NONCLUSTERED INDEX [IX_wb_fuel_transaction_run] ON [wb].[fuel_transaction] ([_run_id]);
GO
