-- Decides whether one step may run. Returns ONE row:
--   can_run (int 0/1), reason, skip_status (Blocked | Skipped | NoOp = step already handled, leave it),
--   blocked_by_entity_id (int, 0 = none; pipelines cannot pass NULL ints reliably)
-- can_run = 0 when:
--   * the step is not Pending (already handled, e.g. Blocked by an upstream failure)
--   * any direct upstream in this run is not Succeeded (Failed/Blocked -> Blocked, else Skipped)
--   * Silver readiness of any source is older than the run start minus the entity SLA
--     (skipped in run_mode force/test)
CREATE PROCEDURE [ctl].[usp_step_can_run]
    @run_id    varchar(64),
    @entity_id int
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @status nvarchar(16), @blocked_by int, @run_started datetime2(3), @run_mode nvarchar(16), @sla int;
    DECLARE @up_id int, @up_name nvarchar(128), @up_status nvarchar(16), @up_root int;
    DECLARE @src nvarchar(256), @ready datetime2(6), @required datetime2(6);

    SELECT @status = s.status, @blocked_by = s.blocked_by_entity_id,
           @run_started = r.started_at, @run_mode = r.run_mode, @sla = e.sla_minutes
    FROM ctl.run_step AS s
    JOIN ctl.run      AS r ON r.run_id = s.run_id
    JOIN ctl.entity   AS e ON e.entity_id = s.entity_id
    WHERE s.run_id = @run_id AND s.entity_id = @entity_id;

    IF @status IS NULL
    BEGIN
        SELECT 0 AS can_run, N'Step not registered for this run.' AS reason,
               N'Skipped' AS skip_status, 0 AS blocked_by_entity_id;
        RETURN;
    END

    IF @status <> N'Pending'
    BEGIN
        SELECT 0 AS can_run, CONCAT(N'Step is already ', @status, N'.') AS reason,
               N'NoOp' AS skip_status, ISNULL(@blocked_by, 0) AS blocked_by_entity_id;
        RETURN;
    END

    SELECT TOP (1) @up_id = us.entity_id, @up_name = ue.entity_name, @up_status = us.status,
                   @up_root = COALESCE(us.blocked_by_entity_id, us.entity_id)
    FROM ctl.entity_dependency AS d
    JOIN ctl.run_step AS us ON us.run_id = @run_id AND us.entity_id = d.depends_on_entity_id
    JOIN ctl.entity   AS ue ON ue.entity_id = us.entity_id
    WHERE d.entity_id = @entity_id
      AND us.status <> N'Succeeded'
    ORDER BY CASE us.status WHEN N'Failed' THEN 1 WHEN N'Blocked' THEN 2 ELSE 3 END, ue.entity_name;

    IF @up_id IS NOT NULL
    BEGIN
        SELECT 0 AS can_run,
               CONCAT(N'Upstream ', @up_name, N' is ', @up_status, N'.') AS reason,
               CASE WHEN @up_status IN (N'Failed', N'Blocked') THEN N'Blocked' ELSE N'Skipped' END AS skip_status,
               CASE WHEN @up_status IN (N'Failed', N'Blocked') THEN @up_root ELSE 0 END AS blocked_by_entity_id;
        RETURN;
    END

    IF @run_mode = N'normal'
    BEGIN
        SET @required = DATEADD(MINUTE, -@sla, CAST(@run_started AS datetime2(6)));

        SELECT TOP (1) @src = es.source_object, @ready = sr.ready_through_ts
        FROM ctl.entity_source AS es
        LEFT JOIN ctl.silver_readiness AS sr ON sr.source_object = es.source_object
        WHERE es.entity_id = @entity_id
          AND (sr.ready_through_ts IS NULL OR sr.ready_through_ts < @required)
        ORDER BY es.source_object;

        IF @src IS NOT NULL
        BEGIN
            SELECT 0 AS can_run,
                   CONCAT(N'Silver not ready: ', @src, N' ready_through=',
                          ISNULL(CONVERT(nvarchar(30), @ready, 126), N'never'),
                          N' < required ', CONVERT(nvarchar(30), @required, 126), N'.') AS reason,
                   N'Skipped' AS skip_status, 0 AS blocked_by_entity_id;
            RETURN;
        END
    END

    SELECT 1 AS can_run, N'OK' AS reason, N'' AS skip_status, 0 AS blocked_by_entity_id;
END
GO
