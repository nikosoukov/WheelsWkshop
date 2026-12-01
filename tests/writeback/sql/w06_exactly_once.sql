-- W06 (CHECK 9, final state after batch 1 + mutate): every Bronze key exactly once, 50,015 active, 15 soft-deleted.
SET NOCOUNT ON;
DECLARE @dups bigint, @active bigint, @deleted bigint, @total bigint, @m nvarchar(2048);
SELECT @dups = COUNT_BIG(*) FROM (SELECT transaction_id FROM wb.fuel_transaction GROUP BY transaction_id HAVING COUNT(*) > 1) AS d;
SELECT @active = SUM(CAST(CASE WHEN is_deleted = 0 THEN 1 ELSE 0 END AS bigint)),
       @deleted = SUM(CAST(CASE WHEN is_deleted = 1 THEN 1 ELSE 0 END AS bigint)),
       @total = COUNT_BIG(*)
FROM wb.fuel_transaction;
IF @dups <> 0
BEGIN
    SET @m = CONCAT('W06: ', @dups, ' duplicated transaction_id values');
    THROW 54060, @m, 1;
END
IF @active <> 50015 OR @deleted <> 15 OR @total <> 50030
BEGIN
    SET @m = CONCAT('W06: active=', @active, ' deleted=', @deleted, ' total=', @total, ' (expected 50015 / 15 / 50030)');
    THROW 54061, @m, 1;
END
SELECT 'PASS' AS status, CONCAT(@total, ' keys once each: ', @active, ' active + ', @deleted, ' soft-deleted') AS detail;
