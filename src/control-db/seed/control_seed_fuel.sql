/*
  Registers the Fuel domain in the control framework (idempotent).
  DAG (dependencies are rows, not code):
    wave 1 (parallel): masterdata.dim_client, masterdata.dim_driver, masterdata.dim_merchant
    wave 2           : masterdata.dim_vehicle            <- dim_client
    wave 3           : fuel.fact_fuel_txn                <- dim_vehicle, dim_driver, dim_merchant, dim_client
    wave 4           : fuel.fact_asset_snapshot          <- dim_vehicle, fact_fuel_txn
*/
SET NOCOUNT ON;

MERGE ctl.entity AS t
USING (VALUES
    (N'masterdata.dim_client',     N'masterdata', N'standard', N'gold', N'scd1',              N'wh_gold', N'masterdata.usp_load_dim_client',     N'daily', 1, 1440, N'<OWNER_MASTERDATA>'),
    (N'masterdata.dim_driver',     N'masterdata', N'standard', N'gold', N'scd1',              N'wh_gold', N'masterdata.usp_load_dim_driver',     N'daily', 1, 1440, N'<OWNER_MASTERDATA>'),
    (N'masterdata.dim_merchant',   N'masterdata', N'standard', N'gold', N'scd1',              N'wh_gold', N'masterdata.usp_load_dim_merchant',   N'daily', 1, 1440, N'<OWNER_MASTERDATA>'),
    (N'masterdata.dim_vehicle',    N'masterdata', N'standard', N'gold', N'scd2',              N'wh_gold', N'masterdata.usp_load_dim_vehicle',    N'daily', 1, 1440, N'<OWNER_MASTERDATA>'),
    (N'fuel.fact_fuel_txn',        N'fuel',       N'standard', N'gold', N'incr_fact',         N'wh_gold', N'fuel.usp_load_fact_fuel_txn',        N'daily', 1, 1440, N'<OWNER_FUEL>'),
    (N'fuel.fact_asset_snapshot',  N'fuel',       N'standard', N'gold', N'multi_source_fact', N'wh_gold', N'fuel.usp_load_fact_asset_snapshot',  N'daily', 1, 1440, N'<OWNER_FUEL>')
) AS s (entity_name, domain, tier, layer, load_pattern, target_warehouse, target_proc, cadence_group, is_active, sla_minutes, owner)
   ON t.entity_name = s.entity_name
WHEN MATCHED THEN
    UPDATE SET domain = s.domain, tier = s.tier, layer = s.layer, load_pattern = s.load_pattern,
               target_warehouse = s.target_warehouse, target_proc = s.target_proc,
               cadence_group = s.cadence_group, is_active = s.is_active, sla_minutes = s.sla_minutes,
               owner = s.owner, updated_at = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (entity_name, domain, tier, layer, load_pattern, target_warehouse, target_proc, cadence_group, is_active, sla_minutes, owner)
    VALUES (s.entity_name, s.domain, s.tier, s.layer, s.load_pattern, s.target_warehouse, s.target_proc, s.cadence_group, s.is_active, s.sla_minutes, s.owner);

-- Dependencies (by name -> id)
DECLARE @dep TABLE (entity_name nvarchar(128), depends_on nvarchar(128));
INSERT INTO @dep (entity_name, depends_on) VALUES
    (N'masterdata.dim_vehicle',   N'masterdata.dim_client'),
    (N'fuel.fact_fuel_txn',       N'masterdata.dim_vehicle'),
    (N'fuel.fact_fuel_txn',       N'masterdata.dim_driver'),
    (N'fuel.fact_fuel_txn',       N'masterdata.dim_merchant'),
    (N'fuel.fact_fuel_txn',       N'masterdata.dim_client'),
    (N'fuel.fact_asset_snapshot', N'masterdata.dim_vehicle'),
    (N'fuel.fact_asset_snapshot', N'fuel.fact_fuel_txn');

DELETE d
FROM ctl.entity_dependency AS d
JOIN ctl.entity AS e ON e.entity_id = d.entity_id
WHERE e.domain IN (N'masterdata', N'fuel')
  AND NOT EXISTS (SELECT 1 FROM @dep AS x
                  JOIN ctl.entity AS a ON a.entity_name = x.entity_name
                  JOIN ctl.entity AS b ON b.entity_name = x.depends_on
                  WHERE a.entity_id = d.entity_id AND b.entity_id = d.depends_on_entity_id);

INSERT INTO ctl.entity_dependency (entity_id, depends_on_entity_id)
SELECT a.entity_id, b.entity_id
FROM @dep AS x
JOIN ctl.entity AS a ON a.entity_name = x.entity_name
JOIN ctl.entity AS b ON b.entity_name = x.depends_on
WHERE NOT EXISTS (SELECT 1 FROM ctl.entity_dependency AS d
                  WHERE d.entity_id = a.entity_id AND d.depends_on_entity_id = b.entity_id);

-- Silver sources (producer names as known by the Bronze->Silver framework)
DECLARE @src TABLE (entity_name nvarchar(128), source_object nvarchar(256), is_driver bit);
INSERT INTO @src (entity_name, source_object, is_driver) VALUES
    (N'masterdata.dim_client',    N'lh_silver.dbo.client',           1),
    (N'masterdata.dim_driver',    N'lh_silver.dbo.driver',           1),
    (N'masterdata.dim_merchant',  N'lh_silver.dbo.merchant',         1),
    (N'masterdata.dim_vehicle',   N'lh_silver.dbo.vehicle',          1),
    (N'fuel.fact_fuel_txn',       N'lh_silver.dbo.fuel_transaction', 1),
    (N'fuel.fact_asset_snapshot', N'lh_silver.dbo.vehicle',          1),
    (N'fuel.fact_asset_snapshot', N'lh_silver.dbo.odometer_reading', 0),
    (N'fuel.fact_asset_snapshot', N'lh_silver.dbo.fuel_transaction', 0);

MERGE ctl.entity_source AS t
USING (SELECT e.entity_id, x.source_object, x.is_driver
       FROM @src AS x JOIN ctl.entity AS e ON e.entity_name = x.entity_name) AS s
   ON t.entity_id = s.entity_id AND t.source_object = s.source_object
WHEN MATCHED THEN UPDATE SET is_driver = s.is_driver
WHEN NOT MATCHED THEN INSERT (entity_id, source_object, is_driver) VALUES (s.entity_id, s.source_object, s.is_driver);

-- Fault-injection rows exist but are inactive (demo toggles them).
INSERT INTO ctl.fault_injection (entity_id, is_active, note)
SELECT e.entity_id, 0, N'Toggle to 1 and start a run with run_mode=test to inject a failure.'
FROM ctl.entity AS e
WHERE e.domain IN (N'masterdata', N'fuel')
  AND NOT EXISTS (SELECT 1 FROM ctl.fault_injection AS f WHERE f.entity_id = e.entity_id);

-- Show the computed waves
SELECT entity_name, wave FROM ctl.v_entity_wave ORDER BY wave, entity_name;
