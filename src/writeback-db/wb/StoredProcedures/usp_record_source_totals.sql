-- Stores the control totals of the Bronze snapshot (Delta version @bronze_version) that a run synchronised to.
-- Computed by Spark in nb_writeback_bronze_to_sql; compared with the target by tests/writeback/sql/w05_parity_with_bronze.sql.
--   @active_rows    COUNT(*) of the Bronze table at that version
--   @sum_amount     SUM(amount) at that version
--   @hash_checksum  SUM over rows of the first 4 bytes of SHA2_256(canonical row) read as an unsigned integer
CREATE PROCEDURE [wb].[usp_record_source_totals]
    @run_id         varchar(64),
    @entity_name    varchar(128),
    @bronze_version bigint,
    @active_rows    bigint,
    @sum_amount     decimal(18,2),
    @hash_checksum  bigint
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @run_log_id bigint;

    SELECT TOP (1) @run_log_id = r.run_log_id
    FROM wb.writeback_run AS r
    WHERE r.run_id = @run_id
      AND r.entity_name = @entity_name
      AND r.status IN ('Succeeded', 'NoChange')
    ORDER BY r.run_log_id DESC;

    IF @run_log_id IS NULL
        THROW 52020, 'No Succeeded/NoChange run log row for this run_id and entity.', 1;

    UPDATE wb.writeback_run
       SET src_bronze_version = @bronze_version,
           src_active_rows    = @active_rows,
           src_sum_amount     = @sum_amount,
           src_hash_checksum  = @hash_checksum
     WHERE run_log_id = @run_log_id;

    SELECT @run_log_id AS run_log_id, @bronze_version AS src_bronze_version, @active_rows AS src_active_rows,
           @sum_amount AS src_sum_amount, @hash_checksum AS src_hash_checksum;
END
GO
