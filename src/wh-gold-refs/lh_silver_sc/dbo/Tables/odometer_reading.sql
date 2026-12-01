CREATE TABLE [dbo].[odometer_reading]
(
    [vehicle_bk]        varchar(8000) NULL,
    [reading_ts]        datetime2(6)  NULL,
    [odometer]          int           NULL,
    [source]            varchar(8000) NULL,
    [_change_type]      varchar(8000) NULL,
    [_commit_version]   bigint        NULL,
    [_commit_timestamp] datetime2(6)  NULL,
    [_is_deleted]       bit           NULL
);
