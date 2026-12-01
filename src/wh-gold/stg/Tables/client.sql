CREATE TABLE [stg].[client]
(
    [client_bk]      varchar(20)   NOT NULL,
    [client_name]    varchar(100)  NULL,
    [industry]       varchar(50)   NULL,
    [hq_state]       char(2)       NULL,
    [account_tier]   varchar(20)   NULL,
    [is_deleted]     bit           NOT NULL,
    [row_hash]       varbinary(32) NOT NULL,
    [commit_version] bigint        NOT NULL,
    [commit_ts]      datetime2(6)  NOT NULL
);
GO
