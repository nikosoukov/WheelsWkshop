-- Every CDC row of fuel_transaction inside the watermark window (post-images,
-- inserts and deletes; pre-images are ignored), with its DQ verdict.
CREATE TABLE [stg].[fuel_txn_window]
(
    [fuel_txn_bk]        varchar(40)    NULL,
    [card_number_masked] varchar(25)    NULL,
    [vehicle_bk]         varchar(20)    NULL,
    [driver_bk]          varchar(20)    NULL,
    [merchant_bk]        varchar(20)    NULL,
    [txn_ts]             datetime2(6)   NULL,
    [gallons]            decimal(9, 3)  NULL,
    [unit_price]         decimal(9, 4)  NULL,
    [amount]             decimal(12, 2) NULL,
    [odometer]           int            NULL,
    [product]            varchar(30)    NULL,
    [change_type]        varchar(20)    NOT NULL,
    [is_deleted]         bit            NOT NULL,
    [commit_version]     bigint         NOT NULL,
    [commit_ts]          datetime2(6)   NOT NULL,
    [dup_cnt]            int            NOT NULL,
    [dq_reason]          varchar(40)    NULL
);
GO
