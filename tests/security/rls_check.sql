/*
  Run this script TWICE in a SQL tool (SSMS, VS Code mssql, Fabric SQL editor), signed in as
  TEST USER A and then TEST USER B (Microsoft Entra auth, MFA). Connection: wh_gold SQL
  connection string, database wh_gold. The users need: item Read on wh_gold (share, Read only)
  + membership of the SQL consumers group (GRANT SELECT ON SCHEMA::rpt_fuel).
  They must NOT be workspace Admin/Member/Contributor and NOT in the engineers group
  (engineers are in rls_bypass in DEV).
*/
-- 1) Who am I for RLS? Must equal the lower-cased UPN stored in sec.user_client.
SELECT USER_NAME() AS user_name, SUSER_SNAME() AS suser_sname, ISNULL(IS_ROLEMEMBER('rls_bypass'), 0) AS in_bypass;

-- 2) Visible clients through the consumer contract (expected: only the entitled clients)
SELECT client_bk, COUNT_BIG(*) AS transactions, SUM(amount) AS fuel_spend
FROM rpt_fuel.v_fuel_transactions
GROUP BY client_bk
ORDER BY client_bk;

-- 3) Daily view - same filter, inherited from the base tables
SELECT client_bk, SUM(fuel_spend) AS fuel_spend
FROM rpt_fuel.v_fuel_spend_daily
GROUP BY client_bk
ORDER BY client_bk;

-- 4) Must FAIL with a permission error (no access outside rpt_fuel / denied schemas)
-- SELECT TOP 1 * FROM sec.user_client;
-- SELECT TOP 1 * FROM etl.watermark;

-- 5) Column-level example: members of rpt_fuel_limited get a permission error on card_number_masked
-- SELECT TOP 1 card_number_masked FROM rpt_fuel.v_fuel_transactions;
