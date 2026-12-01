-- Watermark advances only on success: force fuel.usp_load_fact_fuel_txn to fail right before
-- COMMIT (etl.test_hook) and prove nothing was committed (watermark, load_log, stg, quarantine).
DECLARE @wm_before datetime2(6), @wm_after datetime2(6);
DECLARE @log_before bigint, @log_after bigint, @q_before bigint, @q_after bigint, @stg bigint;
DECLARE @failed bit = 0, @err varchar(2048);

SELECT @wm_before = MAX(last_watermark) FROM etl.watermark WHERE entity_name = 'fuel.fact_fuel_txn';
SELECT @log_before = COUNT_BIG(*) FROM etl.load_log;
SELECT @q_before = COUNT_BIG(*) FROM dq.quarantine_fuel_txn;

DELETE FROM etl.test_hook WHERE proc_name = 'fuel.usp_load_fact_fuel_txn';
INSERT INTO etl.test_hook (proc_name, fail_point, is_active, created_at)
VALUES ('fuel.usp_load_fact_fuel_txn', 'before_commit', 1, SYSUTCDATETIME());

BEGIN TRY
    EXEC fuel.usp_load_fact_fuel_txn @run_id = 'TEST-WATERMARK-HOOK';
END TRY
BEGIN CATCH
    SET @failed = 1;
    SET @err = ERROR_MESSAGE();
END CATCH;

DELETE FROM etl.test_hook WHERE proc_name = 'fuel.usp_load_fact_fuel_txn';

SELECT @wm_after = MAX(last_watermark) FROM etl.watermark WHERE entity_name = 'fuel.fact_fuel_txn';
SELECT @log_after = COUNT_BIG(*) FROM etl.load_log;
SELECT @q_after = COUNT_BIG(*) FROM dq.quarantine_fuel_txn;
SELECT @stg = (SELECT COUNT_BIG(*) FROM stg.fuel_txn_window) + (SELECT COUNT_BIG(*) FROM stg.fuel_txn);

IF @failed = 0 THROW 52061, 'Expected the hooked procedure to fail, but it succeeded', 1;
IF ISNULL(@wm_after, '1900-01-01') <> ISNULL(@wm_before, '1900-01-01') THROW 52062, 'Watermark advanced although the load failed', 1;
IF @log_after <> @log_before THROW 52063, 'etl.load_log got a row although the load failed', 1;
IF @q_after <> @q_before THROW 52064, 'dq.quarantine_fuel_txn changed although the load failed', 1;
IF @stg > 0 THROW 52065, 'stg not clean after the failed load (rollback incomplete)', 1;

SELECT 'PASS' AS status, CONCAT('failure rolled back everything; watermark still ', CONVERT(varchar(30), @wm_before, 126)) AS detail;
