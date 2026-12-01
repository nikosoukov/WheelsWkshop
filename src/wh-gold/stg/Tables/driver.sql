CREATE TABLE [stg].[driver]
(
    [driver_bk]      varchar(20)   NOT NULL,
    [client_bk]      varchar(20)   NULL,
    [driver_name]    varchar(100)  NULL,
    [license_state]  char(2)       NULL,
    [is_deleted]     bit           NOT NULL,
    [row_hash]       varbinary(32) NOT NULL,
    [commit_version] bigint        NOT NULL,
    [commit_ts]      datetime2(6)  NOT NULL
);
GO
