-- Called by the Bronze->Silver framework (and the demo seed notebook) after a
-- successful Silver load: "<source_object> is complete through <ready_through_ts>".
CREATE PROCEDURE [ctl].[usp_set_silver_readiness]
    @source_object        nvarchar(256),
    @ready_through_ts     datetime2(6),
    @bronze_silver_run_id nvarchar(64) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    MERGE ctl.silver_readiness AS t
    USING (SELECT @source_object AS source_object) AS s
       ON t.source_object = s.source_object
    WHEN MATCHED AND @ready_through_ts >= t.ready_through_ts THEN
        UPDATE SET ready_through_ts = @ready_through_ts, bronze_silver_run_id = @bronze_silver_run_id,
                   updated_at = SYSUTCDATETIME()
    WHEN NOT MATCHED THEN
        INSERT (source_object, ready_through_ts, bronze_silver_run_id, updated_at)
        VALUES (@source_object, @ready_through_ts, @bronze_silver_run_id, SYSUTCDATETIME());
END
GO
