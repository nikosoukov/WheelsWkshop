/*
  DEMO RESET of wh_gold data (keeps schema, -1 Unknown members, calendar and entitlements).
  Use the evening before the workshop to return to "Gold empty, Silver batch 1 loaded".
  NEVER run outside a demo environment. Caller must be in role rls_bypass.
*/
TRUNCATE TABLE fuel.fact_fuel_txn;
TRUNCATE TABLE fuel.fact_asset_snapshot;
DELETE FROM masterdata.dim_vehicle  WHERE vehicle_sk  <> -1;
DELETE FROM masterdata.dim_client   WHERE client_sk   <> -1;
DELETE FROM masterdata.dim_driver   WHERE driver_sk   <> -1;
DELETE FROM masterdata.dim_merchant WHERE merchant_sk <> -1;
TRUNCATE TABLE etl.watermark;
TRUNCATE TABLE etl.load_log;
TRUNCATE TABLE etl.test_hook;
TRUNCATE TABLE dq.check_result;
TRUNCATE TABLE dq.quarantine_fuel_txn;
TRUNCATE TABLE stg.client;
TRUNCATE TABLE stg.driver;
TRUNCATE TABLE stg.merchant;
TRUNCATE TABLE stg.vehicle;
TRUNCATE TABLE stg.fuel_txn_window;
TRUNCATE TABLE stg.fuel_txn;
TRUNCATE TABLE stg.asset_changed_keys;
TRUNCATE TABLE stg.asset_snapshot;
GO
SELECT 'wh_gold demo data reset' AS status;
GO
