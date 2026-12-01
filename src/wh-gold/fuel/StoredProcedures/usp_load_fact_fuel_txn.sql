-- =============================================================================
-- fuel.usp_load_fact_fuel_txn  (incremental fact, CDC-aware, with DQ gate)
--
--  1. Window   : Silver rows with _commit_timestamp > watermark, change types
--                insert / update_postimage / delete (pre-images ignored).
--  2. DQ gate  : NULL_BUSINESS_KEY, DUPLICATE_KEY_IN_BATCH (same key twice in one
--                commit version), NEGATIVE_GALLONS, UNKNOWN_MERCHANT.
--                Failing rows -> dq.quarantine_fuel_txn (reason + run_id) and are
--                excluded; one dq.check_result row per check per run.
--                If more than @max_reject_ratio of the window fails, the load
--                ABORTS (THROW) -> the step fails -> downstream entities Blocked.
--  3. Latest version per key, surrogate keys from CURRENT dims (-1 if missing).
--  4. MERGE    : insert new, update changed, deletes -> is_deleted = 1.
--                Never WHEN NOT MATCHED BY SOURCE DELETE.
--  5. Re-key   : rows loaded earlier with vehicle_sk/driver_sk = -1 (late-arriving
--                dimension members) get their real keys once the dims have them.
--  6. Shared business logic computed ONCE for every touched (client, product, day)
--     group: client_daily_avg_ppg and price_per_gallon_variance_vs_client_avg.
--  7. Watermark advances in the same transaction; stg truncated; load logged.
-- NOTE: the identity running this proc must be in database role rls_bypass,
-- otherwise the RLS filter predicate would hide rows from MERGE/UPDATE.
-- =============================================================================
CREATE PROCEDURE [fuel].[usp_load_fact_fuel_txn]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name      varchar(128)  = 'fuel.fact_fuel_txn';
    DECLARE @proc_name        varchar(256)  = 'fuel.usp_load_fact_fuel_txn';
    DECLARE @source_object    varchar(256)  = 'lh_silver_sc.dbo.fuel_transaction';
    DECLARE @max_reject_ratio decimal(5, 4) = 0.5000;   -- DQ hard-stop threshold (tunable)
    DECLARE @started_at       datetime2(6)  = SYSUTCDATETIME();
    DECLARE @now              datetime2(6)  = SYSUTCDATETIME();
    DECLARE @wm               datetime2(6);
    DECLARE @new_wm           datetime2(6);
    DECLARE @rows_window      bigint = 0;
    DECLARE @rows_rejected    bigint = 0;
    DECLARE @rows_merged      bigint = 0;
    DECLARE @rows_rekeyed     bigint = 0;
    DECLARE @rows_deleted     bigint = 0;
    DECLARE @msg              varchar(2048);

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @wm = MAX(last_watermark)
        FROM etl.watermark
        WHERE entity_name = @entity_name AND source_object = @source_object;
        SET @wm = COALESCE(@wm, CAST('1900-01-01' AS datetime2(6)));

        ---------------------------------------------------------------------
        -- 1 + 2. Window with DQ verdict (first failing rule wins)
        ---------------------------------------------------------------------
        TRUNCATE TABLE stg.fuel_txn_window;

        INSERT INTO stg.fuel_txn_window (fuel_txn_bk, card_number_masked, vehicle_bk, driver_bk, merchant_bk,
                                         txn_ts, gallons, unit_price, amount, odometer, product,
                                         change_type, is_deleted, commit_version, commit_ts, dup_cnt, dq_reason)
        SELECT w.fuel_txn_bk, w.card_number_masked, w.vehicle_bk, w.driver_bk, w.merchant_bk,
               w.txn_ts, w.gallons, w.unit_price, w.amount, w.odometer, w.product,
               w.change_type, w.is_deleted, w.commit_version, w.commit_ts, w.dup_cnt,
               CASE
                   WHEN w.fuel_txn_bk IS NULL                                  THEN 'NULL_BUSINESS_KEY'
                   WHEN w.dup_cnt > 1                                          THEN 'DUPLICATE_KEY_IN_BATCH'
                   WHEN w.is_deleted = 0 AND w.gallons < 0                     THEN 'NEGATIVE_GALLONS'
                   WHEN w.is_deleted = 0 AND w.known_merchant_bk IS NULL       THEN 'UNKNOWN_MERCHANT'
                   ELSE NULL
               END
        FROM (
            SELECT CAST(t.fuel_txn_bk        AS varchar(40)) AS fuel_txn_bk,
                   CAST(t.card_number_masked AS varchar(25)) AS card_number_masked,
                   CAST(t.vehicle_bk         AS varchar(20)) AS vehicle_bk,
                   CAST(t.driver_bk          AS varchar(20)) AS driver_bk,
                   CAST(t.merchant_bk        AS varchar(20)) AS merchant_bk,
                   t.txn_ts, t.gallons, t.unit_price, t.amount, t.odometer,
                   CAST(t.product      AS varchar(30)) AS product,
                   CAST(t._change_type AS varchar(20)) AS change_type,
                   CAST(CASE WHEN t._change_type = 'delete' OR t._is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                   t._commit_version   AS commit_version,
                   t._commit_timestamp AS commit_ts,
                   CAST(COUNT(*) OVER (PARTITION BY t.fuel_txn_bk, t._commit_version) AS int) AS dup_cnt,
                   m.merchant_bk AS known_merchant_bk
            FROM lh_silver_sc.dbo.fuel_transaction AS t
            LEFT JOIN masterdata.dim_merchant AS m
                   ON m.merchant_bk = t.merchant_bk
                  AND m.is_deleted = 0
                  AND m.merchant_sk <> -1
            WHERE t._commit_timestamp > @wm
              AND t._change_type IN ('insert', 'update_postimage', 'delete')
        ) AS w;
        SET @rows_window = @@ROWCOUNT;

        SELECT @rows_rejected = COUNT_BIG(*) FROM stg.fuel_txn_window WHERE dq_reason IS NOT NULL;

        -- Quarantine (re-run safe: the same key/version/reason is never quarantined twice).
        INSERT INTO dq.quarantine_fuel_txn (run_id, fuel_txn_bk, reason, change_type, vehicle_bk, driver_bk, merchant_bk,
                                            txn_ts, gallons, unit_price, amount, odometer, product,
                                            source_commit_version, source_commit_ts, quarantined_at)
        SELECT @run_id, w.fuel_txn_bk, w.dq_reason, w.change_type, w.vehicle_bk, w.driver_bk, w.merchant_bk,
               w.txn_ts, w.gallons, w.unit_price, w.amount, w.odometer, w.product,
               w.commit_version, w.commit_ts, @now
        FROM stg.fuel_txn_window AS w
        WHERE w.dq_reason IS NOT NULL
          AND NOT EXISTS (SELECT 1
                          FROM dq.quarantine_fuel_txn AS q
                          WHERE ISNULL(q.fuel_txn_bk, '<null>') = ISNULL(w.fuel_txn_bk, '<null>')
                            AND q.source_commit_version = w.commit_version
                            AND q.reason = w.dq_reason);

        -- One result row per check per run.
        INSERT INTO dq.check_result (run_id, entity_name, check_name, rows_checked, rows_failed, status, checked_at)
        SELECT @run_id, @entity_name, c.check_name, @rows_window,
               COUNT_BIG(w.dq_reason),
               CASE WHEN COUNT_BIG(w.dq_reason) = 0 THEN 'PASS'
                    WHEN @rows_window > 0
                         AND CAST(@rows_rejected AS decimal(19, 4)) / @rows_window > @max_reject_ratio THEN 'ABORT'
                    ELSE 'FAIL' END,
               @now
        FROM (VALUES ('NULL_BUSINESS_KEY'), ('DUPLICATE_KEY_IN_BATCH'), ('NEGATIVE_GALLONS'), ('UNKNOWN_MERCHANT')) AS c(check_name)
        LEFT JOIN stg.fuel_txn_window AS w
               ON w.dq_reason = c.check_name
        GROUP BY c.check_name;

        IF @rows_window > 0 AND CAST(@rows_rejected AS decimal(19, 4)) / @rows_window > @max_reject_ratio
        BEGIN
            SET @msg = CONCAT('DQ gate aborted ', @entity_name, ': ', @rows_rejected, ' of ', @rows_window,
                              ' rows failed checks (threshold ', @max_reject_ratio, ').');
            THROW 51020, @msg, 1;
        END

        ---------------------------------------------------------------------
        -- 3. Latest valid version per key + surrogate keys from current dims
        ---------------------------------------------------------------------
        TRUNCATE TABLE stg.fuel_txn;

        INSERT INTO stg.fuel_txn (fuel_txn_bk, date_sk, txn_ts, vehicle_sk, driver_sk, merchant_sk, client_sk,
                                  vehicle_bk, driver_bk, merchant_bk, client_bk, card_number_masked, product,
                                  gallons, unit_price, amount, odometer, is_out_of_network, is_deleted,
                                  row_hash, commit_version, commit_ts)
        SELECT x.fuel_txn_bk,
               CASE WHEN x.txn_ts IS NULL THEN -1
                    ELSE YEAR(x.txn_ts) * 10000 + MONTH(x.txn_ts) * 100 + DAY(x.txn_ts) END,
               x.txn_ts,
               COALESCE(v.vehicle_sk, -1),
               COALESCE(dr.driver_sk, -1),
               COALESCE(m.merchant_sk, -1),
               COALESCE(c.client_sk, -1),
               x.vehicle_bk, x.driver_bk, x.merchant_bk,
               v.client_bk,
               x.card_number_masked, x.product,
               x.gallons, x.unit_price, x.amount, x.odometer,
               CAST(CASE WHEN m.is_in_network = 0 THEN 1 ELSE 0 END AS bit),
               x.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(ISNULL(x.vehicle_bk, '~'), '|', ISNULL(x.driver_bk, '~'), '|',
                                                 ISNULL(x.merchant_bk, '~'), '|', ISNULL(CONVERT(varchar(30), x.txn_ts, 126), '~'), '|',
                                                 ISNULL(CAST(x.gallons AS varchar(20)), '~'), '|',
                                                 ISNULL(CAST(x.unit_price AS varchar(20)), '~'), '|',
                                                 ISNULL(CAST(x.amount AS varchar(20)), '~'), '|',
                                                 ISNULL(CAST(x.odometer AS varchar(20)), '~'), '|',
                                                 ISNULL(x.product, '~'), '|', ISNULL(x.card_number_masked, '~'))) AS varbinary(32)),
               x.commit_version, x.commit_ts
        FROM (
            SELECT w.*,
                   ROW_NUMBER() OVER (PARTITION BY w.fuel_txn_bk
                                      ORDER BY w.commit_version DESC, w.commit_ts DESC) AS rn
            FROM stg.fuel_txn_window AS w
            WHERE w.dq_reason IS NULL
        ) AS x
        LEFT JOIN masterdata.dim_vehicle  AS v  ON v.vehicle_bk  = x.vehicle_bk  AND v.is_current = 1
        LEFT JOIN masterdata.dim_client   AS c  ON c.client_bk   = v.client_bk
        LEFT JOIN masterdata.dim_driver   AS dr ON dr.driver_bk  = x.driver_bk
        LEFT JOIN masterdata.dim_merchant AS m  ON m.merchant_bk = x.merchant_bk
        WHERE x.rn = 1;

        SELECT @rows_deleted = COUNT_BIG(*) FROM stg.fuel_txn WHERE is_deleted = 1;

        ---------------------------------------------------------------------
        -- 4. MERGE (soft deletes only)
        ---------------------------------------------------------------------
        MERGE fuel.fact_fuel_txn AS t
        USING stg.fuel_txn AS s
           ON t.fuel_txn_bk = s.fuel_txn_bk
        WHEN MATCHED AND (t.row_hash <> s.row_hash OR t.is_deleted <> s.is_deleted) THEN
            UPDATE SET t.date_sk               = s.date_sk,
                       t.txn_ts                = s.txn_ts,
                       t.vehicle_sk            = s.vehicle_sk,
                       t.driver_sk             = s.driver_sk,
                       t.merchant_sk           = s.merchant_sk,
                       t.client_sk             = s.client_sk,
                       t.vehicle_bk            = s.vehicle_bk,
                       t.driver_bk             = s.driver_bk,
                       t.merchant_bk           = s.merchant_bk,
                       t.client_bk             = s.client_bk,
                       t.card_number_masked    = s.card_number_masked,
                       t.product               = s.product,
                       t.gallons               = s.gallons,
                       t.unit_price            = s.unit_price,
                       t.amount                = s.amount,
                       t.odometer              = s.odometer,
                       t.is_out_of_network     = s.is_out_of_network,
                       t.is_deleted            = s.is_deleted,
                       t.row_hash              = s.row_hash,
                       t.source_commit_version = s.commit_version,
                       t.source_commit_ts      = s.commit_ts,
                       t.updated_run_id        = @run_id,
                       t.updated_at            = @now
        WHEN NOT MATCHED BY TARGET AND s.is_deleted = 0 THEN
            INSERT (fuel_txn_bk, date_sk, txn_ts, vehicle_sk, driver_sk, merchant_sk, client_sk,
                    vehicle_bk, driver_bk, merchant_bk, client_bk, card_number_masked, product,
                    gallons, unit_price, amount, odometer, is_out_of_network,
                    client_daily_avg_ppg, price_per_gallon_variance_vs_client_avg, is_deleted, row_hash,
                    source_commit_version, source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
            VALUES (s.fuel_txn_bk, s.date_sk, s.txn_ts, s.vehicle_sk, s.driver_sk, s.merchant_sk, s.client_sk,
                    s.vehicle_bk, s.driver_bk, s.merchant_bk, s.client_bk, s.card_number_masked, s.product,
                    s.gallons, s.unit_price, s.amount, s.odometer, s.is_out_of_network,
                    NULL, NULL, s.is_deleted, s.row_hash,
                    s.commit_version, s.commit_ts, @run_id, @run_id, @now, @now);
        SET @rows_merged = @@ROWCOUNT;

        ---------------------------------------------------------------------
        -- 5. Re-key late-arriving members (-1 -> real key) once dims have them
        ---------------------------------------------------------------------
        UPDATE f
           SET f.vehicle_sk     = v.vehicle_sk,
               f.client_bk      = v.client_bk,
               f.client_sk      = COALESCE(c.client_sk, -1),
               f.updated_run_id = @run_id,
               f.updated_at     = @now
          FROM fuel.fact_fuel_txn AS f
          JOIN masterdata.dim_vehicle AS v
            ON v.vehicle_bk = f.vehicle_bk
           AND v.is_current = 1
          LEFT JOIN masterdata.dim_client AS c
            ON c.client_bk = v.client_bk
         WHERE f.vehicle_sk = -1;
        SET @rows_rekeyed = @@ROWCOUNT;

        UPDATE f
           SET f.driver_sk      = dr.driver_sk,
               f.updated_run_id = @run_id,
               f.updated_at     = @now
          FROM fuel.fact_fuel_txn AS f
          JOIN masterdata.dim_driver AS dr
            ON dr.driver_bk = f.driver_bk
         WHERE f.driver_sk = -1;
        SET @rows_rekeyed = @rows_rekeyed + @@ROWCOUNT;

        ---------------------------------------------------------------------
        -- 6. Shared business logic, computed once, for touched groups only
        ---------------------------------------------------------------------
        UPDATE f
           SET f.client_daily_avg_ppg                    = g.avg_ppg,
               f.price_per_gallon_variance_vs_client_avg = CAST(f.unit_price - g.avg_ppg AS decimal(9, 4))
          FROM fuel.fact_fuel_txn AS f
          JOIN (
                SELECT a.client_bk, a.product, a.date_sk,
                       CAST(SUM(a.amount) / NULLIF(SUM(a.gallons), 0) AS decimal(9, 4)) AS avg_ppg
                FROM fuel.fact_fuel_txn AS a
                JOIN (SELECT DISTINCT client_bk, product, date_sk
                      FROM fuel.fact_fuel_txn
                      WHERE updated_run_id = @run_id
                        AND client_bk IS NOT NULL) AS k
                  ON k.client_bk = a.client_bk
                 AND k.product   = a.product
                 AND k.date_sk   = a.date_sk
                WHERE a.is_deleted = 0
                GROUP BY a.client_bk, a.product, a.date_sk
          ) AS g
            ON g.client_bk = f.client_bk
           AND g.product   = f.product
           AND g.date_sk   = f.date_sk;

        EXEC etl.usp_check_test_hook @proc_name = @proc_name, @fail_point = 'before_commit';

        ---------------------------------------------------------------------
        -- 7. Watermark, cleanup, log - same transaction
        ---------------------------------------------------------------------
        SELECT @new_wm = MAX(commit_ts) FROM stg.fuel_txn_window;
        IF @new_wm IS NOT NULL AND @new_wm > @wm
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @source_object, @new_wm, @run_id, @now);

        TRUNCATE TABLE stg.fuel_txn_window;
        TRUNCATE TABLE stg.fuel_txn;

        INSERT INTO etl.load_log (run_id, entity_name, proc_name, rows_inserted, rows_updated, rows_deleted,
                                  rows_quarantined, rows_affected, watermark_from, watermark_to, started_at, logged_at)
        VALUES (@run_id, @entity_name, @proc_name, 0, @rows_merged + @rows_rekeyed, @rows_deleted,
                @rows_rejected, @rows_merged + @rows_rekeyed, @wm, COALESCE(@new_wm, @wm), @started_at, SYSUTCDATETIME());

        COMMIT TRANSACTION;

        SELECT @rows_merged + @rows_rekeyed AS rows_affected;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        -- Keep evidence of a DQ abort (the rolled-back transaction removed the per-check rows).
        IF ERROR_NUMBER() = 51020
            INSERT INTO dq.check_result (run_id, entity_name, check_name, rows_checked, rows_failed, status, checked_at)
            VALUES (@run_id, @entity_name, 'DQ_GATE_THRESHOLD', @rows_window, @rows_rejected, 'ABORT', SYSUTCDATETIME());
        THROW;
    END CATCH;
END
GO
