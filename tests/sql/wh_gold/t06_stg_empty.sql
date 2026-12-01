-- After a successful load every stg table is empty (truncated inside the same transaction).
DECLARE @rows bigint, @msg varchar(2048);
SELECT @rows = (SELECT COUNT_BIG(*) FROM stg.client) + (SELECT COUNT_BIG(*) FROM stg.driver)
             + (SELECT COUNT_BIG(*) FROM stg.merchant) + (SELECT COUNT_BIG(*) FROM stg.vehicle)
             + (SELECT COUNT_BIG(*) FROM stg.fuel_txn_window) + (SELECT COUNT_BIG(*) FROM stg.fuel_txn)
             + (SELECT COUNT_BIG(*) FROM stg.asset_changed_keys) + (SELECT COUNT_BIG(*) FROM stg.asset_snapshot);
IF @rows > 0 BEGIN SET @msg = CONCAT('stg tables hold ', @rows, ' rows after load'); THROW 52051, @msg, 1; END
SELECT 'PASS' AS status, 'all stg tables empty' AS detail;
