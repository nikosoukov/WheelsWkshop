-- One row per Gold entity (table) managed by the framework.
CREATE TABLE [ctl].[entity]
(
    [entity_id]        int            IDENTITY (1, 1) NOT NULL,
    [entity_name]      nvarchar(128)  NOT NULL,   -- = target table, e.g. masterdata.dim_vehicle
    [domain]           nvarchar(64)   NOT NULL,   -- masterdata | fuel | ...
    [tier]             nvarchar(16)   NOT NULL,   -- standard | regulated
    [layer]            nvarchar(16)   NOT NULL,   -- gold (silver/bronze reserved for the ingestion engine)
    [load_pattern]     nvarchar(32)   NOT NULL,
    [target_warehouse] nvarchar(128)  NOT NULL,
    [target_proc]      nvarchar(256)  NOT NULL,   -- schema.proc in target_warehouse, called with @run_id
    [cadence_group]    nvarchar(32)   NOT NULL,
    [is_active]        bit            NOT NULL CONSTRAINT [DF_entity_is_active] DEFAULT (1),
    [sla_minutes]      int            NOT NULL CONSTRAINT [DF_entity_sla] DEFAULT (1440),
    [owner]            nvarchar(256)  NULL,
    [created_at]       datetime2(3)   NOT NULL CONSTRAINT [DF_entity_created] DEFAULT (SYSUTCDATETIME()),
    [updated_at]       datetime2(3)   NOT NULL CONSTRAINT [DF_entity_updated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_entity] PRIMARY KEY CLUSTERED ([entity_id]),
    CONSTRAINT [UQ_entity_name] UNIQUE ([entity_name]),
    CONSTRAINT [CK_entity_tier] CHECK ([tier] IN (N'standard', N'regulated')),
    CONSTRAINT [CK_entity_layer] CHECK ([layer] IN (N'gold', N'silver', N'bronze')),
    CONSTRAINT [CK_entity_load_pattern] CHECK ([load_pattern] IN (N'scd1', N'scd2', N'incr_fact', N'multi_source_fact', N'full_rebuild')),
    CONSTRAINT [CK_entity_cadence] CHECK ([cadence_group] IN (N'micro_15m', N'hourly', N'daily', N'weekly')),
    CONSTRAINT [CK_entity_target_proc] CHECK ([target_proc] LIKE N'[a-z]%.[a-z]%' AND [target_proc] NOT LIKE N'%[;''" ]%'),
    CONSTRAINT [CK_entity_sla] CHECK ([sla_minutes] > 0)
);
GO
