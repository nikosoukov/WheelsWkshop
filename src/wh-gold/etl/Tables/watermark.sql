-- Watermarks live IN the warehouse so they commit atomically with the load.
-- APPEND-ONLY by design: each successful load INSERTs a new row; the current
-- watermark is MAX(last_watermark) per (entity_name, source_object).
-- Why append-only: Fabric Warehouse detects write-write conflicts at TABLE level
-- for UPDATE/DELETE/MERGE/TRUNCATE. Wave-1 dims run in parallel; if each one
-- UPDATEd a shared watermark table, all but the first commit would abort.
-- INSERTs create new parquet files and do not conflict with each other.
CREATE TABLE [etl].[watermark]
(
    [entity_name]    varchar(128) NOT NULL,
    [source_object]  varchar(256) NOT NULL,
    [last_watermark] datetime2(6) NOT NULL,
    [last_run_id]    varchar(64)  NOT NULL,
    [updated_at]     datetime2(6) NOT NULL
);
GO
