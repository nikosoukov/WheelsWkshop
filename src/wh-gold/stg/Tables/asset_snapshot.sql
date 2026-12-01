CREATE TABLE [stg].[asset_snapshot]
(
    [vehicle_bk]            varchar(20)    NOT NULL,
    [vehicle_sk]            bigint         NOT NULL,
    [client_sk]             bigint         NOT NULL,
    [client_bk]             varchar(20)    NULL,
    [last_odometer]         int            NULL,
    [last_odometer_ts]      datetime2(6)   NULL,
    [last_odometer_source]  varchar(30)    NULL,
    [lifetime_gallons]      decimal(18, 3) NOT NULL,
    [lifetime_fuel_spend]   decimal(18, 2) NOT NULL,
    [txn_count]             int            NOT NULL,
    [last_fuel_ts]          datetime2(6)   NULL,
    [odometer_at_last_fill] int            NULL,
    [miles_since_last_fill] int            NULL,
    [is_deleted]            bit            NOT NULL,
    [row_hash]              varbinary(32)  NOT NULL
);
GO
