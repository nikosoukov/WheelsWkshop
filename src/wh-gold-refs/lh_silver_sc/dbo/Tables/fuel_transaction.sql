CREATE TABLE [dbo].[fuel_transaction]
(
    [fuel_txn_bk]        varchar(8000)  NULL,
    [card_number_masked] varchar(8000)  NULL,
    [vehicle_bk]         varchar(8000)  NULL,
    [driver_bk]          varchar(8000)  NULL,
    [merchant_bk]        varchar(8000)  NULL,
    [txn_ts]             datetime2(6)   NULL,
    [gallons]            decimal(9, 3)  NULL,
    [unit_price]         decimal(9, 4)  NULL,
    [amount]             decimal(12, 2) NULL,
    [odometer]           int            NULL,
    [product]            varchar(8000)  NULL,
    [_change_type]       varchar(8000)  NULL,
    [_commit_version]    bigint         NULL,
    [_commit_timestamp]  datetime2(6)   NULL,
    [_is_deleted]        bit            NULL
);
