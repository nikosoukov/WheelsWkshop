CREATE TABLE [stg].[vehicle]
(
    [vehicle_bk]     varchar(20)   NOT NULL,
    [client_bk]      varchar(20)   NULL,
    [vin]            varchar(17)   NULL,
    [make]           varchar(30)   NULL,
    [model]          varchar(40)   NULL,
    [model_year]     int           NULL,
    [fuel_type]      varchar(20)   NULL,
    [status]         varchar(20)   NULL,
    [is_deleted]     bit           NOT NULL,
    [row_hash]       varbinary(32) NOT NULL,
    [commit_version] bigint        NOT NULL,
    [commit_ts]      datetime2(6)  NOT NULL
);
GO
