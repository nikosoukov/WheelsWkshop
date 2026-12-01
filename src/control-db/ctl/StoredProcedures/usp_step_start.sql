CREATE PROCEDURE [ctl].[usp_step_start]
    @run_id    varchar(64),
    @entity_id int
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE ctl.run_step
       SET status = N'Running', started_at = SYSUTCDATETIME(), attempt = attempt + 1, updated_at = SYSUTCDATETIME()
     WHERE run_id = @run_id AND entity_id = @entity_id AND status = N'Pending';
    IF @@ROWCOUNT = 0
        THROW 50010, N'Step is not Pending - cannot start.', 1;
END
GO
