-- W03 (CHECK 9b): after nb_seed_bronze_fuel batch=mutate, run 2 = 30 inserted, 120 updated, 15 soft-deleted.
SET NOCOUNT ON;
DECLARE @run varchar(64) = '$(RunPrefix)-R2';
DECLARE @status varchar(16), @ins int, @upd int, @del int, @unch int, @m nvarchar(2048);
DECLARE @deleted_flagged bigint, @touched bigint;
SELECT TOP (1) @status = status, @ins = rows_inserted, @upd = rows_updated, @del = rows_deleted, @unch = rows_unchanged
FROM wb.writeback_run WHERE run_id = @run AND entity_name = 'fuel_transaction' ORDER BY run_log_id DESC;
IF @status IS NULL
BEGIN
    SET @m = CONCAT('W03: no run log row for ', @run);
    THROW 54030, @m, 1;
END
IF @status <> 'Succeeded' OR @ins <> 30 OR @upd <> 120 OR @del <> 15
BEGIN
    SET @m = CONCAT('W03: run 2 = ', @status, ' inserted=', @ins, ' updated=', @upd, ' deleted=', @del,
                    ' (expected Succeeded / 30 / 120 / 15)');
    THROW 54031, @m, 1;
END
SELECT @deleted_flagged = SUM(CASE WHEN is_deleted = 1 AND deleted_at_utc IS NOT NULL THEN 1 ELSE 0 END),
       @touched = COUNT_BIG(*)
FROM wb.fuel_transaction WHERE _run_id = @run;
IF @deleted_flagged <> 15 OR @touched <> 165
BEGIN
    SET @m = CONCAT('W03: rows stamped with run 2 = ', @touched, ' (expected 165), soft-deleted with timestamp = ', @deleted_flagged, ' (expected 15)');
    THROW 54032, @m, 1;
END
SELECT 'PASS' AS status, CONCAT('run 2: inserted=', @ins, ', updated=', @upd, ', soft-deleted=', @del, ', unchanged=', @unch) AS detail;
