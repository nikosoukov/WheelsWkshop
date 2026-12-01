/*
  wb.usp_merge_fuel_transaction - applies one staged writeback batch for entity 'fuel_transaction'.

  ONE transaction:
    1. lock the entity's watermark row (UPDLOCK, HOLDLOCK) - concurrent runs of the entity serialize here
    2. latest change per transaction_id ABOVE the watermark (pre-images ignored; replayed rows filtered out)
    3. MERGE: insert new keys, update changed keys, SOFT-delete keys whose last change is a CDF delete;
       a matched row is touched only if row_hash or is_deleted changed -> re-applying the same changes = 0 rows
    4. advance the watermark to MAX(_bronze_version) of the staged rows
    5. log the run (Succeeded) and COMMIT
  Any error -> ROLLBACK (MERGE and watermark undone together), log Failed, re-THROW. The watermark never moves alone.

  @inject_failure = 1 throws AFTER the MERGE and the watermark update, BEFORE COMMIT (CHECK 9d).
  Works unchanged on SQL database in Fabric, Azure SQL Database (Hyperscale) and SQL Server 2017+.
*/
CREATE PROCEDURE [wb].[usp_merge_fuel_transaction]
    @run_id         varchar(64),
    @inject_failure bit = 0
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @entity       varchar(128) = 'fuel_transaction';
    DECLARE @started      datetime2(6) = SYSUTCDATETIME();
    DECLARE @from_version bigint;
    DECLARE @to_version   bigint;
    DECLARE @staged int = 0, @ins int = 0, @upd int = 0, @del int = 0;
    DECLARE @msg nvarchar(4000);
    DECLARE @actions TABLE (merge_action nvarchar(10) NOT NULL, was_deleted bit NULL, now_deleted bit NULL);

    IF @run_id IS NULL OR LTRIM(RTRIM(@run_id)) = ''
        THROW 52000, 'run_id is required.', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- 1. watermark (row lock held until COMMIT/ROLLBACK)
        SELECT @from_version = w.last_bronze_version
        FROM wb.writeback_watermark AS w WITH (UPDLOCK, HOLDLOCK)
        WHERE w.entity_name = @entity;

        IF @from_version IS NULL
            THROW 52001, 'No watermark row for entity fuel_transaction - publish the dacpac (post-deployment script) first.', 1;

        -- 2. last change per key above the watermark; a delete and an insert in the same version -> the insert wins
        SELECT s.transaction_id, s.card_number_masked, s.vehicle_id, s.driver_id, s.merchant_id, s.txn_ts,
               s.gallons, s.unit_price, s.amount, s.odometer, s.product,
               CAST(CASE WHEN s._change_type = 'delete' OR s.is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
               s._bronze_version,
               s._commit_ts,
               HASHBYTES('SHA2_256', CONCAT_WS('|',
                   s.transaction_id,
                   ISNULL(s.card_number_masked, ''),
                   ISNULL(s.vehicle_id, ''),
                   ISNULL(s.driver_id, ''),
                   ISNULL(s.merchant_id, ''),
                   ISNULL(CONVERT(varchar(20), DATEDIFF_BIG(MICROSECOND, CAST('1970-01-01' AS datetime2(6)), s.txn_ts)), ''),
                   ISNULL(CONVERT(varchar(40), s.gallons), ''),
                   ISNULL(CONVERT(varchar(40), s.unit_price), ''),
                   ISNULL(CONVERT(varchar(40), s.amount), ''),
                   ISNULL(CONVERT(varchar(20), s.odometer), ''),
                   ISNULL(s.product, ''))) AS row_hash
        INTO #src
        FROM (SELECT st.*,
                     ROW_NUMBER() OVER (PARTITION BY st.transaction_id
                                        ORDER BY st._bronze_version DESC,
                                                 CASE WHEN st._change_type = 'delete' THEN 0 ELSE 1 END DESC) AS rn
              FROM wb_stg.fuel_transaction AS st
              WHERE st.transaction_id IS NOT NULL
                AND st._bronze_version > @from_version
                AND ISNULL(st._change_type, '') <> 'update_preimage') AS s
        WHERE s.rn = 1;

        SELECT @staged = COUNT(*), @to_version = MAX(_bronze_version) FROM #src;

        -- 3. apply (upsert + soft delete, idempotent via row_hash / is_deleted)
        MERGE wb.fuel_transaction WITH (HOLDLOCK) AS t
        USING #src AS s
            ON t.transaction_id = s.transaction_id
        WHEN MATCHED AND s._bronze_version >= t._bronze_version
                     AND (t.row_hash <> s.row_hash OR t.is_deleted <> s.is_deleted) THEN
            UPDATE SET t.card_number_masked = s.card_number_masked,
                       t.vehicle_id         = s.vehicle_id,
                       t.driver_id          = s.driver_id,
                       t.merchant_id        = s.merchant_id,
                       t.txn_ts             = s.txn_ts,
                       t.gallons            = s.gallons,
                       t.unit_price         = s.unit_price,
                       t.amount             = s.amount,
                       t.odometer           = s.odometer,
                       t.product            = s.product,
                       t.is_deleted         = s.is_deleted,
                       t.deleted_at_utc     = CASE WHEN s.is_deleted = 1 THEN COALESCE(s._commit_ts, SYSUTCDATETIME()) END,
                       t._bronze_version    = s._bronze_version,
                       t._loaded_at_utc     = SYSUTCDATETIME(),
                       t.row_hash           = s.row_hash,
                       t._run_id            = @run_id
        WHEN NOT MATCHED BY TARGET AND s.is_deleted = 0 THEN
            INSERT (transaction_id, card_number_masked, vehicle_id, driver_id, merchant_id, txn_ts, gallons, unit_price,
                    amount, odometer, product, is_deleted, deleted_at_utc, _bronze_version, _loaded_at_utc, row_hash, _run_id)
            VALUES (s.transaction_id, s.card_number_masked, s.vehicle_id, s.driver_id, s.merchant_id, s.txn_ts, s.gallons,
                    s.unit_price, s.amount, s.odometer, s.product, 0, NULL, s._bronze_version, SYSUTCDATETIME(), s.row_hash, @run_id)
        OUTPUT $action, deleted.is_deleted, inserted.is_deleted INTO @actions (merge_action, was_deleted, now_deleted);

        SELECT @ins = ISNULL(SUM(CASE WHEN merge_action = N'INSERT' THEN 1 ELSE 0 END), 0),
               @del = ISNULL(SUM(CASE WHEN merge_action = N'UPDATE' AND now_deleted = 1 AND was_deleted = 0 THEN 1 ELSE 0 END), 0),
               @upd = ISNULL(SUM(CASE WHEN merge_action = N'UPDATE' AND NOT (now_deleted = 1 AND was_deleted = 0) THEN 1 ELSE 0 END), 0)
        FROM @actions;

        -- 4. watermark = MAX(_bronze_version) of the staged rows, same transaction as the MERGE
        IF @to_version IS NOT NULL AND @to_version > @from_version
            UPDATE wb.writeback_watermark
               SET last_bronze_version = @to_version,
                   last_run_id         = @run_id,
                   updated_at_utc      = SYSUTCDATETIME()
             WHERE entity_name = @entity;

        IF @inject_failure = 1
            THROW 52099, 'Injected failure after MERGE and watermark update, before COMMIT (test) - everything rolls back.', 1;

        -- 5. run log + commit
        INSERT wb.writeback_run (run_id, entity_name, status, started_at_utc, ended_at_utc, from_version, to_version,
                                 rows_staged, rows_inserted, rows_updated, rows_deleted, rows_unchanged, message)
        VALUES (@run_id, @entity, 'Succeeded', @started, SYSUTCDATETIME(), @from_version, ISNULL(@to_version, @from_version),
                @staged, @ins, @upd, @del, @staged - @ins - @upd - @del, NULL);

        COMMIT TRANSACTION;

        SELECT @run_id                               AS run_id,
               @entity                               AS entity_name,
               'Succeeded'                           AS status,
               @from_version                         AS from_version,
               ISNULL(@to_version, @from_version)    AS to_version,
               @staged                               AS rows_staged,
               @ins                                  AS rows_inserted,
               @upd                                  AS rows_updated,
               @del                                  AS rows_deleted,
               @staged - @ins - @upd - @del          AS rows_unchanged;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;

        SET @msg = LEFT(CONCAT('Error ', ERROR_NUMBER(), ': ', ERROR_MESSAGE()), 4000);
        INSERT wb.writeback_run (run_id, entity_name, status, started_at_utc, ended_at_utc, from_version, message)
        VALUES (@run_id, @entity, 'Failed', @started, SYSUTCDATETIME(), @from_version, @msg);

        THROW;
    END CATCH
END
GO
