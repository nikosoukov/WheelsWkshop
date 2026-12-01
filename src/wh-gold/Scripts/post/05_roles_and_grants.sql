-- Roles and grants (idempotent). In Fabric, CREATE USER is not available: a GRANT/DENY
-- to an Entra principal creates the database user automatically; role membership can
-- then be added. Connecting still requires item Read on wh_gold (share the warehouse
-- with "Read" only - no "Read all data" / ReadAll - to the SQL consumers group).

-- 1) ETL identity: execute load procs + bypass RLS
GRANT EXECUTE ON SCHEMA::masterdata TO [$(EtlPrincipalName)];
GRANT EXECUTE ON SCHEMA::fuel       TO [$(EtlPrincipalName)];
GRANT EXECUTE ON SCHEMA::etl        TO [$(EtlPrincipalName)];
GO
IF ISNULL(IS_ROLEMEMBER('rls_bypass', '$(EtlPrincipalName)'), 0) = 0
    EXEC ('ALTER ROLE rls_bypass ADD MEMBER [$(EtlPrincipalName)];');
GO

-- 1b) Data stewards + deployment SP (smoke tests check whole tables): bypass RLS too
GRANT VIEW DEFINITION ON SCHEMA::fuel TO [$(RlsBypassGroup)];
GRANT VIEW DEFINITION ON SCHEMA::fuel TO [$(DeploySpName)];
GO
IF ISNULL(IS_ROLEMEMBER('rls_bypass', '$(RlsBypassGroup)'), 0) = 0
    EXEC ('ALTER ROLE rls_bypass ADD MEMBER [$(RlsBypassGroup)];');
IF ISNULL(IS_ROLEMEMBER('rls_bypass', '$(DeploySpName)'), 0) = 0
    EXEC ('ALTER ROLE rls_bypass ADD MEMBER [$(DeploySpName)];');
GO

-- 2) SQL consumers: the rpt_fuel contract ONLY (RLS still applies through the views)
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'rpt_fuel_reader' AND type = 'R')
    EXEC ('CREATE ROLE rpt_fuel_reader AUTHORIZATION dbo;');
GO
GRANT SELECT ON SCHEMA::rpt_fuel TO rpt_fuel_reader;
GRANT SELECT ON SCHEMA::rpt_fuel TO [$(SqlConsumersGroup)];
DENY  SELECT ON SCHEMA::stg      TO [$(SqlConsumersGroup)];
DENY  SELECT ON SCHEMA::etl      TO [$(SqlConsumersGroup)];
DENY  SELECT ON SCHEMA::dq       TO [$(SqlConsumersGroup)];
DENY  SELECT ON SCHEMA::sec      TO [$(SqlConsumersGroup)];
GO
-- Optional hardening once ownership chaining is validated in your warehouse:
-- DENY SELECT ON SCHEMA::fuel TO [$(SqlConsumersGroup)];
-- DENY SELECT ON SCHEMA::masterdata TO [$(SqlConsumersGroup)];

-- 3) Column-level security example: a limited role that cannot read card numbers.
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'rpt_fuel_limited' AND type = 'R')
    EXEC ('CREATE ROLE rpt_fuel_limited AUTHORIZATION dbo;');
GO
GRANT SELECT ON rpt_fuel.v_fuel_transactions
    (fuel_txn_bk, txn_ts, txn_date, client_bk, client_name, vehicle_bk, vin, make, model, fuel_type,
     driver_bk, merchant_bk, merchant_name, merchant_brand, merchant_city, merchant_state, product,
     gallons, unit_price, amount, odometer, is_out_of_network, client_daily_avg_ppg,
     price_per_gallon_variance_vs_client_avg)
    TO rpt_fuel_limited;
GO

-- 4) Engineers may see unmasked driver names.
GRANT UNMASK TO [$(EngineersGroup)];
GO
