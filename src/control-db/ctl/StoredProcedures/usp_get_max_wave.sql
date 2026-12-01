CREATE PROCEDURE [ctl].[usp_get_max_wave]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT ISNULL(MAX(wave), 0) AS max_wave
    FROM ctl.run_step
    WHERE run_id = @run_id;
END
GO
