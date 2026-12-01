-- One row per vehicle (driving table = vehicle). Built from THREE Silver sources
-- (vehicle, odometer_reading, fuel_transaction) with the changed-key-set pattern.
CREATE TABLE [fuel].[fact_asset_snapshot]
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
    [row_hash]              varbinary(32)  NOT NULL,
    [inserted_run_id]       varchar(64)    NOT NULL,
    [updated_run_id]        varchar(64)    NOT NULL,
    [inserted_at]           datetime2(6)   NOT NULL,
    [updated_at]            datetime2(6)   NOT NULL
);
GO
ALTER TABLE [fuel].[fact_asset_snapshot] ADD CONSTRAINT [PK_fact_asset_snapshot] PRIMARY KEY NONCLUSTERED ([vehicle_bk]) NOT ENFORCED;
GO
