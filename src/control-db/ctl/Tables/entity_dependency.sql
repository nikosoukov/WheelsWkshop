-- Dependencies are ROWS, not code: entity_id runs only after depends_on_entity_id succeeded.
CREATE TABLE [ctl].[entity_dependency]
(
    [entity_id]            int          NOT NULL,
    [depends_on_entity_id] int          NOT NULL,
    [created_at]           datetime2(3) NOT NULL CONSTRAINT [DF_dep_created] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_entity_dependency] PRIMARY KEY CLUSTERED ([entity_id], [depends_on_entity_id]),
    CONSTRAINT [FK_dep_entity] FOREIGN KEY ([entity_id]) REFERENCES [ctl].[entity] ([entity_id]),
    CONSTRAINT [FK_dep_upstream] FOREIGN KEY ([depends_on_entity_id]) REFERENCES [ctl].[entity] ([entity_id]),
    CONSTRAINT [CK_dep_not_self] CHECK ([entity_id] <> [depends_on_entity_id])
);
GO
