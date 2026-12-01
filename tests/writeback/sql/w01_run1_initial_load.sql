-- W01 (CHECK 9a): run 1 inserted the 50,000 Bronze rows of batch 1, nothing else.
SET NOCOUNT ON;
DECLARE @run varchar(64) = '$(RunPrefix)-R1';
DECLARE @status varchar(16), @ins int, @upd int, @del int, @m nvarchar(2048);
SELECT TOP (1) @status = status, @ins = rows_inserted, @upd = rows_updated, @del = rows_deleted
FROM wb.writeback_run WHERE run_id = @run AND entity_name = 'fuel_transaction' ORDER BY run_log_id DESC;
IF @status IS NULL
BEGIN
    SET @m = CONCAT('W01: no run log row for ', @run);
    THROW 54010, @m, 1;
END
IF @status <> 'Succeeded' OR @ins <> 50000 OR @upd <> 0 OR @del <> 0
BEGIN
    SET @m = CONCAT('W01: run 1 = ', @status, ' inserted=', @ins, ' updated=', @upd, ' deleted=', @del,
                    ' (expected Succeeded / 50000 / 0 / 0)');
    THROW 54011, @m, 1;
END
SELECT 'PASS' AS status, CONCAT('run 1: inserted=', @ins, ', updated=', @upd, ', soft-deleted=', @del) AS detail;
