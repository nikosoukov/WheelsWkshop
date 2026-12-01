CREATE TABLE [dbo].[driver]
(
    [driver_bk]         varchar(8000) NULL,
    [client_bk]         varchar(8000) NULL,
    [driver_name]       varchar(8000) NULL,
    [license_state]     varchar(8000) NULL,
    [_change_type]      varchar(8000) NULL,
    [_commit_version]   bigint        NULL,
    [_commit_timestamp] datetime2(6)  NULL,
    [_is_deleted]       bit           NULL
);
