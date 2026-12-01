-- Landing table for the existing Bronze->Silver control rows (today stored in a lakehouse
-- table). Column names are ILLUSTRATIVE - align them with the real control table.
-- Loaded by the nb_migrate_control_tables notebook (template).
CREATE TABLE [ctl].[ingest_mapping]
(
    [mapping_id]       int            IDENTITY (1, 1) NOT NULL,
    [source_system]    nvarchar(64)   NOT NULL,
    [source_schema]    nvarchar(128)  NULL,
    [source_table]     nvarchar(256)  NOT NULL,
    [target_lakehouse] nvarchar(128)  NOT NULL,
    [target_schema]    nvarchar(128)  NOT NULL CONSTRAINT [DF_map_schema] DEFAULT (N'dbo'),
    [target_table]     nvarchar(256)  NOT NULL,
    [load_type]        nvarchar(32)   NOT NULL,   -- full | incremental | cdc
    [watermark_column] nvarchar(128)  NULL,
    [primary_keys]     nvarchar(512)  NULL,
    [cdc_enabled]      bit            NOT NULL CONSTRAINT [DF_map_cdc] DEFAULT (0),
    [is_active]        bit            NOT NULL CONSTRAINT [DF_map_active] DEFAULT (1),
    [parallel_group]   int            NOT NULL CONSTRAINT [DF_map_group] DEFAULT (1),
    [extra_json]       nvarchar(max)  NULL,
    [migrated_from]    nvarchar(256)  NULL,
    [migrated_at]      datetime2(3)   NOT NULL CONSTRAINT [DF_map_migrated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_ingest_mapping] PRIMARY KEY CLUSTERED ([mapping_id]),
    CONSTRAINT [UQ_ingest_mapping_target] UNIQUE ([target_lakehouse], [target_schema], [target_table]),
    CONSTRAINT [CK_map_extra_json] CHECK ([extra_json] IS NULL OR ISJSON([extra_json]) = 1)
);
GO
