-- W05 (CHECK 9e, any state): target = Bronze snapshot of the last run with control totals: active row count,
-- SUM(amount) and the row-hash checksum (first 4 bytes of SHA2_256 per row, summed) all match. SKIP before run 1.
SET NOCOUNT ON;
DECLARE @src_v bigint, @src_n bigint, @src_amt decimal(18,2), @src_chk bigint, @run varchar(64);
DECLARE @n bigint, @amt decimal(18,2), @chk bigint, @m nvarchar(2048);
SELECT TOP (1) @run = run_id, @src_v = src_bronze_version, @src_n = src_active_rows, @src_amt = src_sum_amount, @src_chk = src_hash_checksum
FROM wb.writeback_run
WHERE entity_name = 'fuel_transaction' AND src_active_rows IS NOT NULL
ORDER BY run_log_id DESC;
SELECT @n = SUM(CAST(CASE WHEN is_deleted = 0 THEN 1 ELSE 0 END AS bigint)),
       @amt = CAST(SUM(CASE WHEN is_deleted = 0 THEN amount END) AS decimal(18,2)),
       @chk = SUM(CASE WHEN is_deleted = 0 THEN CAST(SUBSTRING(row_hash, 1, 4) AS bigint) END)
FROM wb.fuel_transaction;
IF @run IS NULL
    SELECT 'SKIP' AS status, 'no run has recorded Bronze control totals yet' AS detail;
ELSE
BEGIN
    IF ISNULL(@n, 0) <> @src_n OR ISNULL(@amt, 0) <> ISNULL(@src_amt, 0) OR ISNULL(@chk, 0) <> ISNULL(@src_chk, 0)
    BEGIN
        SET @m = CONCAT('W05: target vs Bronze v', @src_v, ' (run ', @run, '): rows ', @n, ' vs ', @src_n,
                        ', SUM(amount) ', @amt, ' vs ', @src_amt, ', checksum ', @chk, ' vs ', @src_chk);
        THROW 54050, @m, 1;
    END
    SELECT 'PASS' AS status, CONCAT('= Bronze v', @src_v, ': ', @n, ' active rows, SUM(amount) ', @amt, ', checksum ', @chk) AS detail;
END
