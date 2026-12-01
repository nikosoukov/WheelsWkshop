-- Re-run adds zero duplicates: business keys stay unique and there is exactly one current
-- version per vehicle. (run_smoke_tests.py --rerun additionally re-executes every proc and
-- compares row counts before/after.) Runner must be in role rls_bypass.
DECLARE @d bigint, @msg varchar(2048);

SELECT @d = COUNT(*) FROM (SELECT fuel_txn_bk FROM fuel.fact_fuel_txn GROUP BY fuel_txn_bk HAVING COUNT(*) > 1) AS x;
IF @d > 0 BEGIN SET @msg = CONCAT('fact_fuel_txn: ', @d, ' duplicated fuel_txn_bk'); THROW 52001, @msg, 1; END

SELECT @d = COUNT(*) FROM (SELECT vehicle_bk FROM fuel.fact_asset_snapshot GROUP BY vehicle_bk HAVING COUNT(*) > 1) AS x;
IF @d > 0 BEGIN SET @msg = CONCAT('fact_asset_snapshot: ', @d, ' duplicated vehicle_bk'); THROW 52002, @msg, 1; END

SELECT @d = COUNT(*) FROM (SELECT client_bk FROM masterdata.dim_client GROUP BY client_bk HAVING COUNT(*) > 1) AS x;
IF @d > 0 BEGIN SET @msg = CONCAT('dim_client: ', @d, ' duplicated client_bk'); THROW 52003, @msg, 1; END

SELECT @d = COUNT(*) FROM (SELECT driver_bk FROM masterdata.dim_driver GROUP BY driver_bk HAVING COUNT(*) > 1) AS x;
IF @d > 0 BEGIN SET @msg = CONCAT('dim_driver: ', @d, ' duplicated driver_bk'); THROW 52004, @msg, 1; END

SELECT @d = COUNT(*) FROM (SELECT merchant_bk FROM masterdata.dim_merchant GROUP BY merchant_bk HAVING COUNT(*) > 1) AS x;
IF @d > 0 BEGIN SET @msg = CONCAT('dim_merchant: ', @d, ' duplicated merchant_bk'); THROW 52005, @msg, 1; END

SELECT @d = COUNT(*) FROM (SELECT vehicle_bk FROM masterdata.dim_vehicle WHERE is_current = 1 GROUP BY vehicle_bk HAVING COUNT(*) > 1) AS x;
IF @d > 0 BEGIN SET @msg = CONCAT('dim_vehicle: ', @d, ' vehicles with more than one current row'); THROW 52006, @msg, 1; END

SELECT @d = COUNT_BIG(*) FROM fuel.fact_fuel_txn;
IF @d = 0 THROW 52007, 'fact_fuel_txn is empty - load Silver batch 1 and run the pipeline first', 1;

SELECT 'PASS' AS status, CONCAT('keys unique; ', @d, ' fact rows; one current row per vehicle') AS detail;
