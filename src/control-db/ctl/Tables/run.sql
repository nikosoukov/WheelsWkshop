CREATE TABLE [ctl].[run]
(
    [run_id]          varchar(64)    NOT NULL,
    [cadence_group]   nvarchar(32)   NOT NULL,
    [run_mode]        nvarchar(16)   NOT NULL,   -- normal | force (skip readiness) | test (skip readiness + fault injection)
    [triggered_by]    nvarchar(256)  NULL,
    [pipeline_run_id] nvarchar(64)   NULL,
    [status]          nvarchar(24)   NOT NULL,
    [started_at]      datetime2(3)   NOT NULL,
    [ended_at]        datetime2(3)   NULL,
    [message]         nvarchar(4000) NULL,
    CONSTRAINT [PK_run] PRIMARY KEY CLUSTERED ([run_id]),
    CONSTRAINT [CK_run_status] CHECK ([status] IN (N'Running', N'Succeeded', N'SucceededWithSkips', N'Failed')),
    CONSTRAINT [CK_run_mode] CHECK ([run_mode] IN (N'normal', N'force', N'test'))
);
GO
CREATE NONCLUSTERED INDEX [IX_run_cadence_status] ON [ctl].[run] ([cadence_group], [status], [started_at]);
GO
