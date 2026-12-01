-- "Readiness watermark" written by the Bronze->Silver framework on success:
-- Silver table <source_object> is complete through <ready_through_ts>.
CREATE TABLE [ctl].[silver_readiness]
(
    [source_object]        nvarchar(256) NOT NULL,
    [ready_through_ts]     datetime2(6)  NOT NULL,
    [bronze_silver_run_id] nvarchar(64)  NULL,
    [updated_at]           datetime2(3)  NOT NULL CONSTRAINT [DF_ready_updated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_silver_readiness] PRIMARY KEY CLUSTERED ([source_object])
);
GO
