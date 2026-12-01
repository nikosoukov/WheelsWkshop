CREATE TABLE [dbo].[merchant]
(
    [merchant_bk]       varchar(8000) NULL,
    [merchant_name]     varchar(8000) NULL,
    [brand]             varchar(8000) NULL,
    [city]              varchar(8000) NULL,
    [state]             varchar(8000) NULL,
    [is_in_network]     bit           NULL,
    [_change_type]      varchar(8000) NULL,
    [_commit_version]   bigint        NULL,
    [_commit_timestamp] datetime2(6)  NULL,
    [_is_deleted]       bit           NULL
);
