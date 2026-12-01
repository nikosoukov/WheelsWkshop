-- Ends a step. On Failed, ALL transitive downstream steps of this run that are still
-- Pending become Blocked (blocked_by_entity_id = the failed entity) - so nothing
-- downstream of a failure can run, while independent branches continue.
CREATE PROCEDURE [ctl].[usp_step_end]
    @run_id               varchar(64),
    @entity_id            int,
    @status               nvarchar(16),
    @rows                 bigint         = NULL,
    @error                nvarchar(4000) = NULL,
    @blocked_by_entity_id int            = NULL   -- 0 or NULL = none
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @name nvarchar(128);

    IF @status NOT IN (N'Succeeded', N'Failed', N'Blocked', N'Skipped', N'NoOp')
        THROW 50020, N'status must be Succeeded, Failed, Blocked, Skipped or NoOp.', 1;

    IF @status = N'NoOp'   -- step already handled (e.g. duplicate invocation): leave it unchanged
    BEGIN
        SELECT s.run_id, s.entity_id, s.status, s.rows_affected, 0 AS blocked_downstream
        FROM ctl.run_step AS s
        WHERE s.run_id = @run_id AND s.entity_id = @entity_id;
        RETURN;
    END

    SELECT @name = entity_name FROM ctl.entity WHERE entity_id = @entity_id;

    BEGIN TRANSACTION;

    UPDATE ctl.run_step
       SET status               = @status,
           ended_at             = SYSUTCDATETIME(),
           started_at           = ISNULL(started_at, SYSUTCDATETIME()),
           rows_affected        = @rows,
           error_message        = LEFT(@error, 4000),
           blocked_by_entity_id = COALESCE(NULLIF(@blocked_by_entity_id, 0), blocked_by_entity_id),
           updated_at           = SYSUTCDATETIME()
     WHERE run_id = @run_id AND entity_id = @entity_id;

    IF @status = N'Failed'
    BEGIN
        WITH downstream AS (
            SELECT d.entity_id, 1 AS depth
            FROM ctl.entity_dependency AS d
            WHERE d.depends_on_entity_id = @entity_id
            UNION ALL
            SELECT d.entity_id, ds.depth + 1
            FROM downstream AS ds
            JOIN ctl.entity_dependency AS d ON d.depends_on_entity_id = ds.entity_id
            WHERE ds.depth < 90
        )
        UPDATE s
           SET s.status               = N'Blocked',
               s.blocked_by_entity_id = @entity_id,
               s.error_message        = CONCAT(N'Blocked: upstream ', @name, N' failed.'),
               s.ended_at             = SYSUTCDATETIME(),
               s.updated_at           = SYSUTCDATETIME()
          FROM ctl.run_step AS s
         WHERE s.run_id = @run_id
           AND s.status = N'Pending'
           AND s.entity_id IN (SELECT entity_id FROM downstream);
    END

    COMMIT TRANSACTION;

    SELECT s.run_id, s.entity_id, s.status, s.rows_affected,
           (SELECT COUNT(*) FROM ctl.run_step WHERE run_id = @run_id AND blocked_by_entity_id = @entity_id AND status = N'Blocked') AS blocked_downstream
    FROM ctl.run_step AS s
    WHERE s.run_id = @run_id AND s.entity_id = @entity_id;
END
GO
