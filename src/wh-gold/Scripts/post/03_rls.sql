-- Row-level security driven by DATA (sec.user_client).
-- USER_NAME() returns the Entra user principal name for Entra-authenticated users in
-- Fabric Warehouse (verify once with SELECT USER_NAME(); see tests/security/README.md).
-- The default warehouse collation is case-sensitive, hence LOWER() on both sides.
-- Security policies apply to ALL users including dbo/workspace admins, so the predicate
-- exempts members of database role rls_bypass (ETL identity + data stewards). Without
-- that exemption the load procs' MERGE/UPDATE would only see the caller's rows.
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = 'rls_bypass' AND type = 'R')
    EXEC ('CREATE ROLE rls_bypass AUTHORIZATION dbo;');
GO
DROP SECURITY POLICY IF EXISTS sec.client_scope_policy;
GO
DROP FUNCTION IF EXISTS sec.fn_client_filter;
GO
CREATE FUNCTION sec.fn_client_filter (@client_bk AS varchar(20))
RETURNS TABLE
WITH SCHEMABINDING
AS
RETURN
    SELECT 1 AS fn_result
    WHERE IS_ROLEMEMBER('rls_bypass') = 1
       OR EXISTS (SELECT 1
                  FROM sec.user_client AS uc
                  WHERE uc.client_bk = @client_bk
                    AND uc.user_upn  = LOWER(USER_NAME()));
GO
CREATE SECURITY POLICY sec.client_scope_policy
    ADD FILTER PREDICATE sec.fn_client_filter(client_bk) ON fuel.fact_fuel_txn,
    ADD FILTER PREDICATE sec.fn_client_filter(client_bk) ON fuel.fact_asset_snapshot,
    ADD FILTER PREDICATE sec.fn_client_filter(client_bk) ON masterdata.dim_vehicle,
    ADD FILTER PREDICATE sec.fn_client_filter(client_bk) ON masterdata.dim_client
WITH (STATE = ON);
GO
