-- DQ gate: every bad-batch rule quarantined its rows; none of them reached the fact.
DECLARE @reasons int, @leaked bigint, @fails bigint, @msg varchar(2048);

IF NOT EXISTS (SELECT 1 FROM lh_silver_sc.dbo.fuel_transaction WHERE fuel_txn_bk = 'FT-9300001')
    SELECT 'SKIP' AS status, 'Bad batch not loaded - run nb_seed_silver_fuel batch=bad and the pipeline' AS detail;
ELSE
BEGIN
    SELECT @reasons = COUNT(DISTINCT reason)
    FROM dq.quarantine_fuel_txn
    WHERE reason IN ('NULL_BUSINESS_KEY', 'DUPLICATE_KEY_IN_BATCH', 'NEGATIVE_GALLONS', 'UNKNOWN_MERCHANT');

    SELECT @leaked = COUNT(*) FROM fuel.fact_fuel_txn
    WHERE fuel_txn_bk IN ('FT-9300001', 'FT-9100001', 'FT-9100002', 'FT-9100003', 'FT-9200001', 'FT-9200002', 'FT-9200003');

    SELECT @fails = COUNT(*) FROM dq.check_result WHERE entity_name = 'fuel.fact_fuel_txn' AND status IN ('FAIL', 'ABORT');

    IF @reasons < 4 BEGIN SET @msg = CONCAT('Only ', @reasons, ' of 4 DQ reasons found in dq.quarantine_fuel_txn'); THROW 52041, @msg, 1; END
    IF @leaked > 0 BEGIN SET @msg = CONCAT(@leaked, ' bad rows reached fuel.fact_fuel_txn'); THROW 52042, @msg, 1; END
    IF @fails = 0 THROW 52043, 'dq.check_result has no FAIL row for fuel.fact_fuel_txn', 1;

    SELECT 'PASS' AS status, CONCAT('4 DQ rules quarantined rows; 0 leaked; ', @fails, ' FAIL check results') AS detail;
END
