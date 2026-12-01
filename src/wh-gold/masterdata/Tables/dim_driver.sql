-- SCD1. driver_name gets a dynamic data mask in Scripts/post/04_ddm.sql
-- (SQL surface only; Direct Lake reads Delta files, so driver_name is NOT in sm_fuel).
CREATE TABLE [masterdata].[dim_driver]
(
    [driver_sk]        bigint IDENTITY NOT NULL,
    [driver_bk]        varchar(20)   NOT NULL,
    [client_bk]        varchar(20)   NULL,
    [driver_name]      varchar(100)  NULL,
    [license_state]    char(2)       NULL,
    [row_hash]         varbinary(32) NULL,
    [is_deleted]       bit           NOT NULL,
    [source_commit_ts] datetime2(6)  NULL,
    [inserted_run_id]  varchar(64)   NOT NULL,
    [updated_run_id]   varchar(64)   NOT NULL,
    [inserted_at]      datetime2(6)  NOT NULL,
    [updated_at]       datetime2(6)  NOT NULL
);
GO
ALTER TABLE [masterdata].[dim_driver] ADD CONSTRAINT [PK_dim_driver] PRIMARY KEY NONCLUSTERED ([driver_sk]) NOT ENFORCED;
GO
