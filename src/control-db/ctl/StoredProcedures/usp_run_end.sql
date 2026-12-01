-- Closes a run. Steps still Pending become Skipped; steps still Running become Failed
-- when the run is forced to Failed. Final status: Failed if any step Failed/Blocked,
-- SucceededWithSkips if any Skipped, else Succeeded. Returns ONE row (for a Lookup).
CREATE PROCEDURE [ctl].[usp_run_end]
    @run_id  varchar(64),
    @status  nvarchar(24)   = NULL,
    @message nvarchar(4000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @final nvarchar(24);

    IF NOT EXISTS (SELECT 1 FROM ctl.run WHERE run_id = @run_id)
        THROW 50030, N'Unknown run_id.', 1;

    BEGIN TRANSACTION;

    IF @status = N'Failed'
        UPDATE ctl.run_step
           SET status = N'Failed', ended_at = SYSUTCDATETIME(), updated_at = SYSUTCDATETIME(),
               error_message = ISNULL(error_message, N'Run ended while the step was running.')
         WHERE run_id = @run_id AND status = N'Running';

    UPDATE ctl.run_step
       SET status = N'Skipped', ended_at = SYSUTCDATETIME(), updated_at = SYSUTCDATETIME(),
           error_message = ISNULL(error_message, N'Not executed before the run ended.')
     WHERE run_id = @run_id AND status IN (N'Pending', N'Running');

    SELECT @final = CASE
            WHEN @status = N'Failed' THEN N'Failed'
            WHEN EXISTS (SELECT 1 FROM ctl.run_step WHERE run_id = @run_id AND status IN (N'Failed', N'Blocked')) THEN N'Failed'
            WHEN EXISTS (SELECT 1 FROM ctl.run_step WHERE run_id = @run_id AND status = N'Skipped') THEN N'SucceededWithSkips'
            ELSE N'Succeeded' END;

    UPDATE ctl.run
       SET status = @final, ended_at = SYSUTCDATETIME(), message = LEFT(@message, 4000)
     WHERE run_id = @run_id;

    COMMIT TRANSACTION;

    SELECT r.run_id, r.status, r.started_at, r.ended_at,
           v.succeeded, v.failed, v.blocked, v.skipped, v.rows_affected,
           CONCAT(N'succeeded=', v.succeeded, N' failed=', v.failed, N' blocked=', v.blocked,
                  N' skipped=', v.skipped) AS summary
    FROM ctl.run AS r
    JOIN ctl.v_run_summary AS v ON v.run_id = r.run_id
    WHERE r.run_id = @run_id;
END
GO
