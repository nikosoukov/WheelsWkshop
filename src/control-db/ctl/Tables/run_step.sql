CREATE TABLE [ctl].[run_step]
(
    [run_id]               varchar(64)    NOT NULL,
    [entity_id]            int            NOT NULL,
    [wave]                 int            NOT NULL,
    [status]               nvarchar(16)   NOT NULL,
    [started_at]           datetime2(3)   NULL,
    [ended_at]             datetime2(3)   NULL,
    [rows_affected]        bigint         NULL,
    [error_message]        nvarchar(4000) NULL,
    [blocked_by_entity_id] int            NULL,
    [attempt]              int            NOT NULL CONSTRAINT [DF_step_attempt] DEFAULT (0),
    [updated_at]           datetime2(3)   NOT NULL CONSTRAINT [DF_step_updated] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_run_step] PRIMARY KEY CLUSTERED ([run_id], [entity_id]),
    CONSTRAINT [FK_step_run] FOREIGN KEY ([run_id]) REFERENCES [ctl].[run] ([run_id]),
    CONSTRAINT [FK_step_entity] FOREIGN KEY ([entity_id]) REFERENCES [ctl].[entity] ([entity_id]),
    CONSTRAINT [FK_step_blocked_by] FOREIGN KEY ([blocked_by_entity_id]) REFERENCES [ctl].[entity] ([entity_id]),
    CONSTRAINT [CK_step_status] CHECK ([status] IN (N'Pending', N'Running', N'Succeeded', N'Failed', N'Blocked', N'Skipped'))
);
GO
CREATE NONCLUSTERED INDEX [IX_run_step_wave] ON [ctl].[run_step] ([run_id], [wave], [status]);
GO
