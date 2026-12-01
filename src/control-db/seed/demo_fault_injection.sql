/*
  DEMO D6: inject a failure on masterdata.dim_vehicle.
  1) run this script with @enable = 1
  2) run pl_gold_orchestrator with run_mode = test
  3) expect: dim_vehicle Failed, fact_fuel_txn + fact_asset_snapshot Blocked,
             dim_client/dim_driver/dim_merchant Succeeded
  4) run again with @enable = 0 and a normal run to recover
*/
DECLARE @enable bit = 1;          -- set to 0 to switch it off
DECLARE @entity nvarchar(128) = N'masterdata.dim_vehicle';

UPDATE f
   SET f.is_active = @enable, f.updated_at = SYSUTCDATETIME()
  FROM ctl.fault_injection AS f
  JOIN ctl.entity AS e ON e.entity_id = f.entity_id
 WHERE e.entity_name = @entity;

SELECT e.entity_name, f.is_active FROM ctl.fault_injection AS f JOIN ctl.entity AS e ON e.entity_id = f.entity_id ORDER BY e.entity_name;
