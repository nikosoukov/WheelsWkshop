-- W02 (CHECK 9d): the injected failure rolled back MERGE + watermark together: the failed run is logged as Failed,
-- no target row carries its run id, and the next successful run started from the SAME watermark as the failed one.
SET NOCOUNT ON;
DECLARE @fail varchar(64) = '$(RunPrefix)-FAIL', @r1 varchar(64) = '$(RunPrefix)-R1', @r2 varchar(64) = '$(RunPrefix)-R2';
DECLARE @status varchar(16), @fail_from bigint, @r1_to bigint, @r2_from bigint, @rows_with_fail bigint, @m nvarchar(2048);
SELECT TOP (1) @status = status, @fail_from = from_version
FROM wb.writeback_run WHERE run_id = @fail AND entity_name = 'fuel_transaction' ORDER BY run_log_id DESC;
SELECT TOP (1) @r1_to = to_version FROM wb.writeback_run WHERE run_id = @r1 AND status = 'Succeeded' ORDER BY run_log_id DESC;
SELECT TOP (1) @r2_from = from_version FROM wb.writeback_run WHERE run_id = @r2 AND status = 'Succeeded' ORDER BY run_log_id DESC;
SELECT @rows_with_fail = COUNT_BIG(*) FROM wb.fuel_transaction WHERE _run_id = @fail;
IF @status IS NULL
BEGIN
    SET @m = CONCAT('W02: no run log row for ', @fail, ' (run the notebook with inject_failure = True)');
    THROW 54020, @m, 1;
END
IF @status <> 'Failed'
BEGIN
    SET @m = CONCAT('W02: injected run status = ', @status, ' (expected Failed)');
    THROW 54021, @m, 1;
END
IF @rows_with_fail <> 0
BEGIN
    SET @m = CONCAT('W02: ', @rows_with_fail, ' target rows carry the failed run id - the MERGE was not rolled back');
    THROW 54022, @m, 1;
END
IF @fail_from IS NULL OR @fail_from <> @r1_to OR (@r2_from IS NOT NULL AND @r2_from <> @r1_to)
BEGIN
    SET @m = CONCAT('W02: watermark moved: run1.to=', @r1_to, ' fail.from=', @fail_from, ' run2.from=', @r2_from);
    THROW 54023, @m, 1;
END
SELECT 'PASS' AS status,
       CONCAT('failed run rolled back: 0 rows with its run id; watermark stayed at ', @r1_to,
              CASE WHEN @r2_from IS NULL THEN ' (run 2 not yet executed)' ELSE '; run 2 started from it' END) AS detail;
