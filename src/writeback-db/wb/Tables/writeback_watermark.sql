-- Last Bronze Delta version applied per entity. -1 = nothing applied yet (first run reads from version 0).
-- Lives in the TARGET database so it commits in the same transaction as the MERGE: it can never run ahead of the data.
CREATE TABLE [wb].[writeback_watermark]
(
    [entity_name]         varchar(128) NOT NULL,
    [last_bronze_version] bigint       NOT NULL CONSTRAINT [DF_wb_watermark_version] DEFAULT (-1),
    [last_run_id]         varchar(64)  NULL,
    [updated_at_utc]      datetime2(6) NOT NULL CONSTRAINT [DF_wb_watermark_updated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_wb_writeback_watermark] PRIMARY KEY CLUSTERED ([entity_name]),
    CONSTRAINT [FK_wb_watermark_entity] FOREIGN KEY ([entity_name]) REFERENCES [wb].[writeback_entity] ([entity_name])
);
GO
