-- SCD1. Also the target of the CTAS + validate + sp_rename swap demo
-- (masterdata.usp_rebuild_dim_merchant_ctas). Not under the RLS policy on purpose.
CREATE TABLE [masterdata].[dim_merchant]
(
    [merchant_sk]      bigint IDENTITY NOT NULL,
    [merchant_bk]      varchar(20)   NOT NULL,
    [merchant_name]    varchar(100)  NULL,
    [brand]            varchar(50)   NULL,
    [city]             varchar(60)   NULL,
    [state]            char(2)       NULL,
    [is_in_network]    bit           NOT NULL,
    [row_hash]         varbinary(32) NULL,
    [is_deleted]       bit           NOT NULL,
    [source_commit_ts] datetime2(6)  NULL,
    [inserted_run_id]  varchar(64)   NOT NULL,
    [updated_run_id]   varchar(64)   NOT NULL,
    [inserted_at]      datetime2(6)  NOT NULL,
    [updated_at]       datetime2(6)  NOT NULL
);
GO
ALTER TABLE [masterdata].[dim_merchant] ADD CONSTRAINT [PK_dim_merchant] PRIMARY KEY NONCLUSTERED ([merchant_sk]) NOT ENFORCED;
GO
