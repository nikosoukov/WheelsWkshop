-- Starts a run for one cadence group: validates the DAG, creates ctl.run and one
-- Pending ctl.run_step per active entity with its wave. Returns ONE row (for a
-- pipeline Lookup): run_id, max_wave, entity_count, source_tables_csv.
CREATE PROCEDURE [ctl].[usp_run_start]
    @cadence_group   nvarchar(32),
    @triggered_by    nvarchar(256) = NULL,
    @run_mode        nvarchar(16)  = N'normal',
    @pipeline_run_id nvarchar(64)  = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @run_id varchar(64);
    DECLARE @msg nvarchar(2048);
    DECLARE @cycle nvarchar(2000);
    DECLARE @active int;
    DECLARE @waved int;

    IF @run_mode NOT IN (N'normal', N'force', N'test')
        THROW 50000, N'run_mode must be normal, force or test.', 1;

    SELECT TOP (1) @cycle = CONCAT(entity_name, N' via ', cycle_path) FROM ctl.v_entity_cycle;
    IF @cycle IS NOT NULL
    BEGIN
        SET @msg = CONCAT(N'Dependency cycle detected: ', @cycle);
        THROW 50001, @msg, 1;
    END

    SELECT @active = COUNT(*) FROM ctl.entity WHERE is_active = 1 AND cadence_group = @cadence_group;
    SELECT @waved  = COUNT(*) FROM ctl.v_entity_wave WHERE cadence_group = @cadence_group;
    IF @active = 0
    BEGIN
        SET @msg = CONCAT(N'No active entities for cadence group ', @cadence_group, N'.');
        THROW 50002, @msg, 1;
    END
    IF @waved <> @active
    BEGIN
        SET @msg = CONCAT(N'Only ', @waved, N' of ', @active, N' active entities are reachable in the DAG.');
        THROW 50003, @msg, 1;
    END

    -- No overlapping runs of the same cadence (avoids concurrent writers on the same
    -- warehouse tables, which Fabric would abort as write-write conflicts).
    IF @run_mode <> N'test' AND EXISTS (SELECT 1 FROM ctl.run
                                        WHERE cadence_group = @cadence_group
                                          AND status = N'Running'
                                          AND run_mode <> N'test'
                                          AND started_at > DATEADD(HOUR, -6, SYSUTCDATETIME()))
    BEGIN
        SET @msg = CONCAT(N'A ', @cadence_group, N' run is already Running. Close it with ctl.usp_run_end first.');
        THROW 50004, @msg, 1;
    END

    SET @run_id = CONCAT('RUN-', FORMAT(SYSUTCDATETIME(), 'yyyyMMdd-HHmmss'), '-',
                         LEFT(REPLACE(CONVERT(varchar(36), NEWID()), '-', ''), 8));

    BEGIN TRANSACTION;

    INSERT INTO ctl.run (run_id, cadence_group, run_mode, triggered_by, pipeline_run_id, status, started_at)
    VALUES (@run_id, @cadence_group, @run_mode, @triggered_by, @pipeline_run_id, N'Running', SYSUTCDATETIME());

    INSERT INTO ctl.run_step (run_id, entity_id, wave, status)
    SELECT @run_id, w.entity_id, w.wave, N'Pending'
    FROM ctl.v_entity_wave AS w
    WHERE w.cadence_group = @cadence_group;

    COMMIT TRANSACTION;

    SELECT @run_id AS run_id,
           (SELECT MAX(wave) FROM ctl.run_step WHERE run_id = @run_id) AS max_wave,
           (SELECT COUNT(*)  FROM ctl.run_step WHERE run_id = @run_id) AS entity_count,
           (SELECT STRING_AGG(t.tbl, N',') WITHIN GROUP (ORDER BY t.tbl)
            FROM (SELECT DISTINCT
                         -- lh_silver.dbo.vehicle -> dbo.vehicle
                         RIGHT(src.source_object, LEN(src.source_object) - CHARINDEX(N'.', src.source_object)) AS tbl
                  FROM ctl.run_step AS s
                  JOIN ctl.entity_source AS src ON src.entity_id = s.entity_id
                  WHERE s.run_id = @run_id) AS t) AS source_tables_csv;
END
GO
