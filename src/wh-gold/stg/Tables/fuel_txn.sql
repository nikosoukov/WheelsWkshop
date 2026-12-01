-- Valid (DQ-passed), latest-version-per-key rows with resolved surrogate keys.
CREATE TABLE [stg].[fuel_txn]
(
    [fuel_txn_bk]        varchar(40)    NOT NULL,
    [date_sk]            int            NOT NULL,
    [txn_ts]             datetime2(6)   NULL,
    [vehicle_sk]         bigint         NOT NULL,
    [driver_sk]          bigint         NOT NULL,
    [merchant_sk]        bigint         NOT NULL,
    [client_sk]          bigint         NOT NULL,
    [vehicle_bk]         varchar(20)    NULL,
    [driver_bk]          varchar(20)    NULL,
    [merchant_bk]        varchar(20)    NULL,
    [client_bk]          varchar(20)    NULL,
    [card_number_masked] varchar(25)    NULL,
    [product]            varchar(30)    NULL,
    [gallons]            decimal(9, 3)  NULL,
    [unit_price]         decimal(9, 4)  NULL,
    [amount]             decimal(12, 2) NULL,
    [odometer]           int            NULL,
    [is_out_of_network]  bit            NOT NULL,
    [is_deleted]         bit            NOT NULL,
    [row_hash]           varbinary(32)  NOT NULL,
    [commit_version]     bigint         NOT NULL,
    [commit_ts]          datetime2(6)   NOT NULL
);
GO
