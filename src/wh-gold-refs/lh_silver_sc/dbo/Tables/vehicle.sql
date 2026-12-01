CREATE TABLE [dbo].[vehicle]
(
    [vehicle_bk]        varchar(8000) NULL,
    [client_bk]         varchar(8000) NULL,
    [vin]               varchar(8000) NULL,
    [make]              varchar(8000) NULL,
    [model]             varchar(8000) NULL,
    [model_year]        int           NULL,
    [fuel_type]         varchar(8000) NULL,
    [status]            varchar(8000) NULL,
    [_change_type]      varchar(8000) NULL,
    [_commit_version]   bigint        NULL,
    [_commit_timestamp] datetime2(6)  NULL,
    [_is_deleted]       bit           NULL
);
