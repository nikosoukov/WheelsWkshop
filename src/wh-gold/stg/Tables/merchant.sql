CREATE TABLE [stg].[merchant]
(
    [merchant_bk]    varchar(20)   NOT NULL,
    [merchant_name]  varchar(100)  NULL,
    [brand]          varchar(50)   NULL,
    [city]           varchar(60)   NULL,
    [state]          char(2)       NULL,
    [is_in_network]  bit           NOT NULL,
    [is_deleted]     bit           NOT NULL,
    [row_hash]       varbinary(32) NOT NULL,
    [commit_version] bigint        NOT NULL,
    [commit_ts]      datetime2(6)  NOT NULL
);
GO
