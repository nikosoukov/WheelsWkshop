-- SCD2 by row_hash. One current row per vehicle_bk (is_current = 1).
-- Deletes expire the current row and flag it is_deleted = 1.
CREATE TABLE [masterdata].[dim_vehicle]
(
    [vehicle_sk]      bigint IDENTITY NOT NULL,
    [vehicle_bk]      varchar(20)   NOT NULL,
    [client_bk]       varchar(20)   NULL,
    [vin]             varchar(17)   NULL,
    [make]            varchar(30)   NULL,
    [model]           varchar(40)   NULL,
    [model_year]      int           NULL,
    [fuel_type]       varchar(20)   NULL,
    [status]          varchar(20)   NULL,
    [row_hash]        varbinary(32) NULL,
    [effective_from]  datetime2(6)  NOT NULL,
    [effective_to]    datetime2(6)  NOT NULL,
    [is_current]      bit           NOT NULL,
    [is_deleted]      bit           NOT NULL,
    [inserted_run_id] varchar(64)   NOT NULL,
    [updated_run_id]  varchar(64)   NOT NULL,
    [inserted_at]     datetime2(6)  NOT NULL,
    [updated_at]      datetime2(6)  NOT NULL
);
GO
ALTER TABLE [masterdata].[dim_vehicle] ADD CONSTRAINT [PK_dim_vehicle] PRIMARY KEY NONCLUSTERED ([vehicle_sk]) NOT ENFORCED;
GO
