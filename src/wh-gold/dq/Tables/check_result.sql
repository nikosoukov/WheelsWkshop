CREATE TABLE [dq].[check_result]
(
    [run_id]       varchar(64)  NOT NULL,
    [entity_name]  varchar(128) NOT NULL,
    [check_name]   varchar(60)  NOT NULL,
    [rows_checked] bigint       NOT NULL,
    [rows_failed]  bigint       NOT NULL,
    [status]       varchar(10)  NOT NULL,   -- PASS | FAIL (rows quarantined, load continues) | ABORT (threshold exceeded)
    [checked_at]   datetime2(6) NOT NULL
);
GO
