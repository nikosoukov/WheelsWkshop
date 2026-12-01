-- Run log: one row per attempt. Succeeded rows are written INSIDE the MERGE transaction; Failed rows after the
-- rollback; NoChange rows by the notebook when Bronze has no new version. src_* = control totals of the Bronze
-- snapshot the run synchronised to (computed by Spark), used by the parity check (CHECK 9e).
CREATE TABLE [wb].[writeback_run]
(
    [run_log_id]         bigint          IDENTITY (1, 1) NOT NULL,
    [run_id]             varchar(64)     NOT NULL,
    [entity_name]        varchar(128)    NOT NULL,
    [status]             varchar(16)     NOT NULL,
    [started_at_utc]     datetime2(6)    NOT NULL,
    [ended_at_utc]       datetime2(6)    NULL,
    [from_version]       bigint          NULL,
    [to_version]         bigint          NULL,
    [rows_staged]        int             NULL,
    [rows_inserted]      int             NULL,
    [rows_updated]       int             NULL,
    [rows_deleted]       int             NULL,
    [rows_unchanged]     int             NULL,
    [src_bronze_version] bigint          NULL,
    [src_active_rows]    bigint          NULL,
    [src_sum_amount]     decimal(18,2)   NULL,
    [src_hash_checksum]  bigint          NULL,
    [message]            nvarchar(4000)  NULL,
    CONSTRAINT [PK_wb_writeback_run] PRIMARY KEY CLUSTERED ([run_log_id]),
    CONSTRAINT [CK_wb_writeback_run_status] CHECK ([status] IN ('Succeeded', 'Failed', 'NoChange'))
);
GO
CREATE NONCLUSTERED INDEX [IX_wb_writeback_run_run] ON [wb].[writeback_run] ([entity_name], [run_id]);
GO
