-- One row per successful entity load (written inside the load transaction).
CREATE TABLE [etl].[load_log]
(
    [run_id]           varchar(64)  NOT NULL,
    [entity_name]      varchar(128) NOT NULL,
    [proc_name]        varchar(256) NOT NULL,
    [rows_inserted]    bigint       NOT NULL,
    [rows_updated]     bigint       NOT NULL,
    [rows_deleted]     bigint       NOT NULL,
    [rows_quarantined] bigint       NOT NULL,
    [rows_affected]    bigint       NOT NULL,
    [watermark_from]   datetime2(6) NULL,
    [watermark_to]     datetime2(6) NULL,
    [started_at]       datetime2(6) NOT NULL,
    [logged_at]        datetime2(6) NOT NULL
);
GO
