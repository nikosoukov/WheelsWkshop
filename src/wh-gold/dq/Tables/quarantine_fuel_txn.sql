CREATE TABLE [dq].[quarantine_fuel_txn]
(
    [run_id]                varchar(64)    NOT NULL,
    [fuel_txn_bk]           varchar(40)    NULL,
    [reason]                varchar(40)    NOT NULL,
    [change_type]           varchar(20)    NOT NULL,
    [vehicle_bk]            varchar(20)    NULL,
    [driver_bk]             varchar(20)    NULL,
    [merchant_bk]           varchar(20)    NULL,
    [txn_ts]                datetime2(6)   NULL,
    [gallons]               decimal(9, 3)  NULL,
    [unit_price]            decimal(9, 4)  NULL,
    [amount]                decimal(12, 2) NULL,
    [odometer]              int            NULL,
    [product]               varchar(30)    NULL,
    [source_commit_version] bigint         NOT NULL,
    [source_commit_ts]      datetime2(6)   NOT NULL,
    [quarantined_at]        datetime2(6)   NOT NULL
);
GO
