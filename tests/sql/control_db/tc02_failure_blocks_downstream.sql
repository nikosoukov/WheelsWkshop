-- Failure injection in the control plane: dim_client fails -> every transitive downstream
-- entity is Blocked, independent branches are untouched, run ends Failed.
SET NOCOUNT ON;
DECLARE @start TABLE (run_id varchar(64), max_wave int, entity_count int, source_tables_csv nvarchar(max));
DECLARE @endstep TABLE (run_id varchar(64), entity_id int, status nvarchar(16), rows_affected bigint, blocked_downstream int);
DECLARE @canrun TABLE (can_run int, reason nvarchar(4000), skip_status nvarchar(16), blocked_by_entity_id int);
DECLARE @endrun TABLE (run_id varchar(64), status nvarchar(24), started_at datetime2(3), ended_at datetime2(3),
                       succeeded int, failed int, blocked int, skipped int, rows_affected bigint, summary nvarchar(4000));
DECLARE @run varchar(64), @client int, @vehicle int, @bad int;

INSERT INTO @start EXEC ctl.usp_run_start @cadence_group = N'daily', @triggered_by = N'smoke-test tc02', @run_mode = N'test';
SELECT @run = run_id FROM @start;
SELECT @client = entity_id FROM ctl.entity WHERE entity_name = N'masterdata.dim_client';
SELECT @vehicle = entity_id FROM ctl.entity WHERE entity_name = N'masterdata.dim_vehicle';

INSERT INTO @endstep EXEC ctl.usp_step_end @run_id = @run, @entity_id = @client, @status = N'Failed',
                                           @error = N'smoke test: injected failure';

SELECT @bad = COUNT(*)
FROM ctl.run_step AS s JOIN ctl.entity AS e ON e.entity_id = s.entity_id
WHERE s.run_id = @run
  AND e.entity_name IN (N'masterdata.dim_vehicle', N'fuel.fact_fuel_txn', N'fuel.fact_asset_snapshot')
  AND (s.status <> N'Blocked' OR s.blocked_by_entity_id <> @client);
IF @bad > 0 THROW 53011, N'Downstream of dim_client is not fully Blocked', 1;

SELECT @bad = COUNT(*)
FROM ctl.run_step AS s JOIN ctl.entity AS e ON e.entity_id = s.entity_id
WHERE s.run_id = @run AND e.entity_name IN (N'masterdata.dim_driver', N'masterdata.dim_merchant') AND s.status <> N'Pending';
IF @bad > 0 THROW 53012, N'Independent entities (dim_driver, dim_merchant) were affected', 1;

INSERT INTO @canrun EXEC ctl.usp_step_can_run @run_id = @run, @entity_id = @vehicle;
IF (SELECT can_run FROM @canrun) <> 0 THROW 53013, N'usp_step_can_run allowed a Blocked step', 1;

INSERT INTO @endrun EXEC ctl.usp_run_end @run_id = @run, @message = N'smoke test tc02';
IF (SELECT status FROM @endrun) <> N'Failed' THROW 53014, N'Run did not end Failed', 1;

SELECT 'PASS' AS status, CONCAT('run ', @run, ': dim_client Failed -> 3 downstream Blocked; driver/merchant untouched') AS detail;
