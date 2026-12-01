-- A dependency cycle is detected and usp_run_start refuses to run (everything rolled back).
SET NOCOUNT ON;
DECLARE @client int, @snapshot int, @cycles int, @err int = 0;
SELECT @client = entity_id FROM ctl.entity WHERE entity_name = N'masterdata.dim_client';
SELECT @snapshot = entity_id FROM ctl.entity WHERE entity_name = N'fuel.fact_asset_snapshot';

BEGIN TRANSACTION;
INSERT INTO ctl.entity_dependency (entity_id, depends_on_entity_id) VALUES (@client, @snapshot);  -- closes a loop
SELECT @cycles = COUNT(*) FROM ctl.v_entity_cycle;
BEGIN TRY
    EXEC ctl.usp_run_start @cadence_group = N'daily', @triggered_by = N'smoke-test tc03', @run_mode = N'test';
END TRY
BEGIN CATCH
    SET @err = ERROR_NUMBER();
END CATCH;
IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;

IF ISNULL(@cycles, 0) = 0 THROW 53021, N'v_entity_cycle did not detect the injected cycle', 1;
IF @err <> 50001 THROW 53022, N'usp_run_start did not refuse to start with a cycle (expected error 50001)', 1;
IF EXISTS (SELECT 1 FROM ctl.v_entity_cycle) THROW 53023, N'Cycle still present after rollback', 1;
SELECT 'PASS' AS status, CONCAT(@cycles, ' entities on the injected cycle detected; run refused; rolled back') AS detail;
