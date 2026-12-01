-- Metadata-driven writeback: one row per Bronze table written back. The notebook reads source, key, staging,
-- procedure and hash columns from here, so adding an entity = a row + a staging/target table + a MERGE proc.
CREATE TABLE [wb].[writeback_entity]
(
    [entity_name]    varchar(128)   NOT NULL,
    [source_table]   varchar(256)   NOT NULL,   -- Spark name of the Bronze Delta table (CDF enabled)
    [key_columns]    varchar(512)   NOT NULL,   -- comma separated business key
    [staging_table]  varchar(256)   NOT NULL,
    [target_table]   varchar(256)   NOT NULL,
    [merge_proc]     varchar(256)   NOT NULL,
    [hash_columns]   varchar(2000)  NOT NULL,   -- canonical column order of row_hash (Spark recomputes it for parity)
    [amount_column]  varchar(128)   NULL,       -- control-total column (SUM) used by the parity check
    [is_active]      bit            NOT NULL CONSTRAINT [DF_wb_writeback_entity_active] DEFAULT (1),
    [notes]          nvarchar(1000) NULL,
    [updated_at_utc] datetime2(6)   NOT NULL CONSTRAINT [DF_wb_writeback_entity_updated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_wb_writeback_entity] PRIMARY KEY CLUSTERED ([entity_name])
);
GO
