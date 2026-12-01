-- Control-plane fault injection target. When ctl.fault_injection is active for an
-- entity and the run_mode is 'test', ctl.usp_get_wave_entities returns this proc
-- instead of the real one, so the pipeline sees a genuine SQL failure without any
-- change to the real load procedures.
CREATE PROCEDURE [etl].[usp_inject_failure]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @msg varchar(2048) = CONCAT('Injected failure for run ', @run_id, ' (ctl.fault_injection)');
    THROW 51999, @msg, 1;
END
GO
