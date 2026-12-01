CREATE TABLE [dbo].[client]
(
    [client_bk]         varchar(8000) NULL,
    [client_name]       varchar(8000) NULL,
    [industry]          varchar(8000) NULL,
    [hq_state]          varchar(8000) NULL,
    [account_tier]      varchar(8000) NULL,
    [onboarded_date]    date          NULL,
    [_change_type]      varchar(8000) NULL,
    [_commit_version]   bigint        NULL,
    [_commit_timestamp] datetime2(6)  NULL,
    [_is_deleted]       bit           NULL
);
