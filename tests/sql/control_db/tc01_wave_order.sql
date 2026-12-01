-- Dependencies are rows, not code: the DAG computes the expected waves.
SET NOCOUNT ON;
DECLARE @bad int, @msg nvarchar(2048);
SELECT @bad = COUNT(*)
FROM (VALUES (N'masterdata.dim_client', 1), (N'masterdata.dim_driver', 1), (N'masterdata.dim_merchant', 1),
             (N'masterdata.dim_vehicle', 2), (N'fuel.fact_fuel_txn', 3), (N'fuel.fact_asset_snapshot', 4)) AS x (entity_name, expected)
LEFT JOIN ctl.v_entity_wave AS w ON w.entity_name = x.entity_name
WHERE ISNULL(w.wave, -1) <> x.expected;
IF @bad > 0
BEGIN
    SET @msg = CONCAT(@bad, N' entities are not in their expected wave (run seed/control_seed_fuel.sql)');
    THROW 53001, @msg, 1;
END
SELECT 'PASS' AS status, 'waves: dims 1 | dim_vehicle 2 | fact_fuel_txn 3 | fact_asset_snapshot 4' AS detail;
