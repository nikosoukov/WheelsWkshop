-- Logs a run that did not reach the MERGE procedure: NoChange (Bronze has no new version) or Failed (Spark-side
-- error before the MERGE). Never touches the watermark.
CREATE PROCEDURE [wb].[usp_log_writeback_run]
    @run_id       varchar(64),
    @entity_name  varchar(128),
    @status       varchar(16),
    @from_version bigint         = NULL,
    @message      nvarchar(4000) = NULL
AS
BEGIN
    SET NOCOUNT ON;

    IF @status NOT IN ('NoChange', 'Failed')
        THROW 52010, 'status must be NoChange or Failed (Succeeded is written by the MERGE procedure).', 1;

    INSERT wb.writeback_run (run_id, entity_name, status, started_at_utc, ended_at_utc, from_version, to_version,
                             rows_staged, rows_inserted, rows_updated, rows_deleted, rows_unchanged, message)
    VALUES (@run_id, @entity_name, @status, SYSUTCDATETIME(), SYSUTCDATETIME(), @from_version,
            CASE WHEN @status = 'NoChange' THEN @from_version END,
            CASE WHEN @status = 'NoChange' THEN 0 END, CASE WHEN @status = 'NoChange' THEN 0 END,
            CASE WHEN @status = 'NoChange' THEN 0 END, CASE WHEN @status = 'NoChange' THEN 0 END,
            CASE WHEN @status = 'NoChange' THEN 0 END, LEFT(@message, 4000));

    SELECT @run_id AS run_id, @entity_name AS entity_name, @status AS status, @from_version AS from_version;
END
GO
