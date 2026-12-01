-- W04 (CHECK 9c): run 3 without a new Bronze version = 0 changes; the watermark did not move.
SET NOCOUNT ON;
DECLARE @run varchar(64) = '$(RunPrefix)-R3', @r2 varchar(64) = '$(RunPrefix)-R2';
DECLARE @status varchar(16), @ins int, @upd int, @del int, @r2_to bigint, @wm bigint, @rows bigint, @m nvarchar(2048);
SELECT TOP (1) @status = status, @ins = ISNULL(rows_inserted, 0), @upd = ISNULL(rows_updated, 0), @del = ISNULL(rows_deleted, 0)
FROM wb.writeback_run WHERE run_id = @run AND entity_name = 'fuel_transaction' ORDER BY run_log_id DESC;
SELECT TOP (1) @r2_to = to_version FROM wb.writeback_run WHERE run_id = @r2 AND status = 'Succeeded' ORDER BY run_log_id DESC;
SELECT @wm = last_bronze_version FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction';
SELECT @rows = COUNT_BIG(*) FROM wb.fuel_transaction WHERE _run_id = @run;
IF @status IS NULL
BEGIN
    SET @m = CONCAT('W04: no run log row for ', @run);
    THROW 54040, @m, 1;
END
IF @status NOT IN ('NoChange', 'Succeeded') OR @ins + @upd + @del <> 0 OR @rows <> 0
BEGIN
    SET @m = CONCAT('W04: run 3 = ', @status, ' changes=', @ins + @upd + @del, ' rows stamped=', @rows, ' (expected 0)');
    THROW 54041, @m, 1;
END
IF @wm <> @r2_to
BEGIN
    SET @m = CONCAT('W04: watermark ', @wm, ' <> run 2 to_version ', @r2_to);
    THROW 54042, @m, 1;
END
SELECT 'PASS' AS status, CONCAT('run 3: ', @status, ', 0 changes, watermark still ', @wm) AS detail;
