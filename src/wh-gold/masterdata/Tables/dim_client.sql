-- SCD1. client_sk = BIGINT IDENTITY (values unique, not sequential). -1 = Unknown member.
CREATE TABLE [masterdata].[dim_client]
(
    [client_sk]        bigint IDENTITY NOT NULL,
    [client_bk]        varchar(20)   NOT NULL,
    [client_name]      varchar(100)  NULL,
    [industry]         varchar(50)   NULL,
    [hq_state]         char(2)       NULL,
    [account_tier]     varchar(20)   NULL,
    [row_hash]         varbinary(32) NULL,
    [is_deleted]       bit           NOT NULL,
    [source_commit_ts] datetime2(6)  NULL,
    [inserted_run_id]  varchar(64)   NOT NULL,
    [updated_run_id]   varchar(64)   NOT NULL,
    [inserted_at]      datetime2(6)  NOT NULL,
    [updated_at]       datetime2(6)  NOT NULL
);
GO
ALTER TABLE [masterdata].[dim_client] ADD CONSTRAINT [PK_dim_client] PRIMARY KEY NONCLUSTERED ([client_sk]) NOT ENFORCED;
GO
