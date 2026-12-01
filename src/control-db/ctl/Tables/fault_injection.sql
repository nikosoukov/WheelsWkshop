-- Demo/test only: when is_active = 1 and the run_mode is 'test', the entity's proc is
-- replaced by etl.usp_inject_failure in ctl.usp_get_wave_entities.
CREATE TABLE [ctl].[fault_injection]
(
    [entity_id]  int            NOT NULL,
    [is_active]  bit            NOT NULL CONSTRAINT [DF_fault_active] DEFAULT (0),
    [note]       nvarchar(400)  NULL,
    [updated_at] datetime2(3)   NOT NULL CONSTRAINT [DF_fault_updated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_fault_injection] PRIMARY KEY CLUSTERED ([entity_id]),
    CONSTRAINT [FK_fault_entity] FOREIGN KEY ([entity_id]) REFERENCES [ctl].[entity] ([entity_id])
);
GO
