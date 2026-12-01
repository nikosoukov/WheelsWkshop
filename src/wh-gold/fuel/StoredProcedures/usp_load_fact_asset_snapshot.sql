-- =============================================================================
-- fuel.usp_load_fact_asset_snapshot  ("changed-key set" pattern)
--
-- Question answered: "How do incremental loads capture changes in joined tables
-- when the driving table is unchanged? e.g. only the odometer value and date
-- change for Fact_Asset."
--
--  1. Three independent watermarks (vehicle, odometer_reading, fuel_transaction).
--     Each window is bounded [wm, new_wm] so keys and watermarks agree.
--  2. UNION the vehicle_bk values that changed in ANY source since ITS OWN
--     watermark -> stg.asset_changed_keys (change_source kept for the demo).
--  3. Recompute FULL snapshot rows for those keys only, from current Silver
--     (odometer readings) and Gold (dim_vehicle latest version, fact_fuel_txn).
--  4. MERGE by vehicle_bk (update only when row_hash differs).
--  5. Advance ALL THREE watermarks in the same transaction; truncate stg; log.
-- A vehicle whose row never changed but got a new odometer reading is picked up
-- through step 2 via odometer_reading alone.
-- =============================================================================
CREATE PROCEDURE [fuel].[usp_load_fact_asset_snapshot]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name  varchar(128) = 'fuel.fact_asset_snapshot';
    DECLARE @proc_name    varchar(256) = 'fuel.usp_load_fact_asset_snapshot';
    DECLARE @src_vehicle  varchar(256) = 'lh_silver_sc.dbo.vehicle';
    DECLARE @src_odometer varchar(256) = 'lh_silver_sc.dbo.odometer_reading';
    DECLARE @src_txn      varchar(256) = 'lh_silver_sc.dbo.fuel_transaction';
    DECLARE @floor        datetime2(6) = CAST('1900-01-01' AS datetime2(6));
    DECLARE @started_at   datetime2(6) = SYSUTCDATETIME();
    DECLARE @now          datetime2(6) = SYSUTCDATETIME();
    DECLARE @wm_vehicle   datetime2(6);
    DECLARE @wm_odometer  datetime2(6);
    DECLARE @wm_txn       datetime2(6);
    DECLARE @nw_vehicle   datetime2(6);
    DECLARE @nw_odometer  datetime2(6);
    DECLARE @nw_txn       datetime2(6);
    DECLARE @keys         bigint = 0;
    DECLARE @rows_merged  bigint = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- 1. Per-source watermarks
        SELECT @wm_vehicle  = MAX(CASE WHEN source_object = @src_vehicle  THEN last_watermark END),
               @wm_odometer = MAX(CASE WHEN source_object = @src_odometer THEN last_watermark END),
               @wm_txn      = MAX(CASE WHEN source_object = @src_txn      THEN last_watermark END)
        FROM etl.watermark
        WHERE entity_name = @entity_name;

        SET @wm_vehicle  = COALESCE(@wm_vehicle,  @floor);
        SET @wm_odometer = COALESCE(@wm_odometer, @floor);
        SET @wm_txn      = COALESCE(@wm_txn,      @floor);

        SELECT @nw_vehicle  = MAX(_commit_timestamp) FROM lh_silver_sc.dbo.vehicle          WHERE _commit_timestamp > @wm_vehicle;
        SELECT @nw_odometer = MAX(_commit_timestamp) FROM lh_silver_sc.dbo.odometer_reading WHERE _commit_timestamp > @wm_odometer;
        SELECT @nw_txn      = MAX(_commit_timestamp) FROM lh_silver_sc.dbo.fuel_transaction WHERE _commit_timestamp > @wm_txn;

        -- 2. Changed-key set (bounded windows)
        TRUNCATE TABLE stg.asset_changed_keys;

        INSERT INTO stg.asset_changed_keys (vehicle_bk, change_source)
        SELECT DISTINCT CAST(v.vehicle_bk AS varchar(20)), 'vehicle'
        FROM lh_silver_sc.dbo.vehicle AS v
        WHERE v._commit_timestamp > @wm_vehicle AND v._commit_timestamp <= @nw_vehicle
          AND v.vehicle_bk IS NOT NULL
        UNION
        SELECT DISTINCT CAST(o.vehicle_bk AS varchar(20)), 'odometer_reading'
        FROM lh_silver_sc.dbo.odometer_reading AS o
        WHERE o._commit_timestamp > @wm_odometer AND o._commit_timestamp <= @nw_odometer
          AND o.vehicle_bk IS NOT NULL
        UNION
        SELECT DISTINCT CAST(t.vehicle_bk AS varchar(20)), 'fuel_transaction'
        FROM lh_silver_sc.dbo.fuel_transaction AS t
        WHERE t._commit_timestamp > @wm_txn AND t._commit_timestamp <= @nw_txn
          AND t.vehicle_bk IS NOT NULL;

        SELECT @keys = COUNT_BIG(DISTINCT vehicle_bk) FROM stg.asset_changed_keys;

        -- 3. Recompute full rows for the changed keys only
        TRUNCATE TABLE stg.asset_snapshot;

        WITH k AS (
            SELECT DISTINCT vehicle_bk FROM stg.asset_changed_keys
        ),
        veh AS (   -- latest dimension version (current, or the expired/deleted one)
            SELECT dv.vehicle_bk, dv.vehicle_sk, dv.client_bk, dv.is_deleted
            FROM (
                SELECT v.vehicle_bk, v.vehicle_sk, v.client_bk,
                       CAST(CASE WHEN v.is_current = 0 AND v.is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                       ROW_NUMBER() OVER (PARTITION BY v.vehicle_bk
                                          ORDER BY v.is_current DESC, v.effective_from DESC, v.vehicle_sk DESC) AS rn
                FROM masterdata.dim_vehicle AS v
                JOIN k ON k.vehicle_bk = v.vehicle_bk
            ) AS dv
            WHERE dv.rn = 1
        ),
        odo_versions AS (   -- latest version of each (vehicle, reading_ts) reading in Silver
            SELECT ov.vehicle_bk, ov.reading_ts, ov.odometer, ov.reading_source, ov.change_type, ov.is_deleted
            FROM (
                SELECT CAST(o.vehicle_bk AS varchar(20)) AS vehicle_bk,
                       o.reading_ts,
                       o.odometer,
                       CAST(o.source AS varchar(30)) AS reading_source,
                       o._change_type AS change_type,
                       o._is_deleted  AS is_deleted,
                       ROW_NUMBER() OVER (PARTITION BY o.vehicle_bk, o.reading_ts
                                          ORDER BY o._commit_version DESC, o._commit_timestamp DESC) AS rn
                FROM lh_silver_sc.dbo.odometer_reading AS o
                JOIN k ON k.vehicle_bk = o.vehicle_bk
                WHERE o._change_type IN ('insert', 'update_postimage', 'delete')
                  AND o._commit_timestamp <= COALESCE(@nw_odometer, @wm_odometer)
            ) AS ov
            WHERE ov.rn = 1
        ),
        readings AS (   -- odometer candidates from BOTH Silver readings and Gold fuel transactions
            SELECT vehicle_bk, odometer, reading_ts, reading_source
            FROM odo_versions
            WHERE change_type <> 'delete' AND ISNULL(is_deleted, 0) = 0 AND odometer IS NOT NULL
            UNION ALL
            SELECT f.vehicle_bk, f.odometer, f.txn_ts, 'fuel_transaction'
            FROM fuel.fact_fuel_txn AS f
            JOIN k ON k.vehicle_bk = f.vehicle_bk
            WHERE f.is_deleted = 0 AND f.odometer IS NOT NULL
        ),
        last_reading AS (
            SELECT r.vehicle_bk, r.odometer, r.reading_ts, r.reading_source
            FROM (
                SELECT rd.vehicle_bk, rd.odometer, rd.reading_ts, rd.reading_source,
                       ROW_NUMBER() OVER (PARTITION BY rd.vehicle_bk
                                          ORDER BY rd.reading_ts DESC, rd.odometer DESC) AS rn
                FROM readings AS rd
            ) AS r
            WHERE r.rn = 1
        ),
        fuel_agg AS (
            SELECT fa.vehicle_bk,
                   SUM(fa.gallons)  AS lifetime_gallons,
                   SUM(fa.amount)   AS lifetime_fuel_spend,
                   COUNT(*)         AS txn_count,
                   MAX(fa.txn_ts)   AS last_fuel_ts,
                   MAX(CASE WHEN fa.rn_last = 1 THEN fa.odometer END) AS odometer_at_last_fill
            FROM (
                SELECT f.vehicle_bk, f.gallons, f.amount, f.txn_ts, f.odometer,
                       ROW_NUMBER() OVER (PARTITION BY f.vehicle_bk
                                          ORDER BY f.txn_ts DESC, f.fuel_txn_bk DESC) AS rn_last
                FROM fuel.fact_fuel_txn AS f
                JOIN k ON k.vehicle_bk = f.vehicle_bk
                WHERE f.is_deleted = 0
            ) AS fa
            GROUP BY fa.vehicle_bk
        )
        INSERT INTO stg.asset_snapshot (vehicle_bk, vehicle_sk, client_sk, client_bk, last_odometer, last_odometer_ts,
                                        last_odometer_source, lifetime_gallons, lifetime_fuel_spend, txn_count,
                                        last_fuel_ts, odometer_at_last_fill, miles_since_last_fill, is_deleted, row_hash)
        SELECT veh.vehicle_bk,
               veh.vehicle_sk,
               COALESCE(c.client_sk, -1),
               veh.client_bk,
               lr.odometer,
               lr.reading_ts,
               lr.reading_source,
               CAST(COALESCE(fx.lifetime_gallons, 0) AS decimal(18, 3)),
               CAST(COALESCE(fx.lifetime_fuel_spend, 0) AS decimal(18, 2)),
               COALESCE(fx.txn_count, 0),
               fx.last_fuel_ts,
               fx.odometer_at_last_fill,
               CASE WHEN lr.odometer IS NOT NULL AND fx.odometer_at_last_fill IS NOT NULL
                         AND lr.odometer >= fx.odometer_at_last_fill
                    THEN lr.odometer - fx.odometer_at_last_fill END,
               veh.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(veh.vehicle_sk, '|', ISNULL(veh.client_bk, '~'), '|',
                                                 ISNULL(CAST(lr.odometer AS varchar(20)), '~'), '|',
                                                 ISNULL(CONVERT(varchar(30), lr.reading_ts, 126), '~'), '|',
                                                 ISNULL(lr.reading_source, '~'), '|',
                                                 ISNULL(CAST(fx.lifetime_gallons AS varchar(40)), '~'), '|',
                                                 ISNULL(CAST(fx.lifetime_fuel_spend AS varchar(40)), '~'), '|',
                                                 ISNULL(CAST(fx.txn_count AS varchar(20)), '~'), '|',
                                                 ISNULL(CONVERT(varchar(30), fx.last_fuel_ts, 126), '~'), '|',
                                                 ISNULL(CAST(fx.odometer_at_last_fill AS varchar(20)), '~'), '|',
                                                 CAST(veh.is_deleted AS char(1)))) AS varbinary(32))
        FROM veh
        LEFT JOIN masterdata.dim_client AS c ON c.client_bk = veh.client_bk
        LEFT JOIN last_reading AS lr ON lr.vehicle_bk = veh.vehicle_bk
        LEFT JOIN fuel_agg     AS fx ON fx.vehicle_bk = veh.vehicle_bk;

        -- 4. MERGE (driving table = vehicle; keys without any dimension row are skipped
        --    until the vehicle arrives, which then re-triggers them through 'vehicle')
        MERGE fuel.fact_asset_snapshot AS t
        USING stg.asset_snapshot AS s
           ON t.vehicle_bk = s.vehicle_bk
        WHEN MATCHED AND t.row_hash <> s.row_hash THEN
            UPDATE SET t.vehicle_sk            = s.vehicle_sk,
                       t.client_sk             = s.client_sk,
                       t.client_bk             = s.client_bk,
                       t.last_odometer         = s.last_odometer,
                       t.last_odometer_ts      = s.last_odometer_ts,
                       t.last_odometer_source  = s.last_odometer_source,
                       t.lifetime_gallons      = s.lifetime_gallons,
                       t.lifetime_fuel_spend   = s.lifetime_fuel_spend,
                       t.txn_count             = s.txn_count,
                       t.last_fuel_ts          = s.last_fuel_ts,
                       t.odometer_at_last_fill = s.odometer_at_last_fill,
                       t.miles_since_last_fill = s.miles_since_last_fill,
                       t.is_deleted            = s.is_deleted,
                       t.row_hash              = s.row_hash,
                       t.updated_run_id        = @run_id,
                       t.updated_at            = @now
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (vehicle_bk, vehicle_sk, client_sk, client_bk, last_odometer, last_odometer_ts, last_odometer_source,
                    lifetime_gallons, lifetime_fuel_spend, txn_count, last_fuel_ts, odometer_at_last_fill,
                    miles_since_last_fill, is_deleted, row_hash, inserted_run_id, updated_run_id, inserted_at, updated_at)
            VALUES (s.vehicle_bk, s.vehicle_sk, s.client_sk, s.client_bk, s.last_odometer, s.last_odometer_ts, s.last_odometer_source,
                    s.lifetime_gallons, s.lifetime_fuel_spend, s.txn_count, s.last_fuel_ts, s.odometer_at_last_fill,
                    s.miles_since_last_fill, s.is_deleted, s.row_hash, @run_id, @run_id, @now, @now);
        SET @rows_merged = @@ROWCOUNT;

        EXEC etl.usp_check_test_hook @proc_name = @proc_name, @fail_point = 'before_commit';

        -- 5. Advance all three watermarks in the same transaction
        IF @nw_vehicle IS NOT NULL AND @nw_vehicle > @wm_vehicle
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @src_vehicle, @nw_vehicle, @run_id, @now);
        IF @nw_odometer IS NOT NULL AND @nw_odometer > @wm_odometer
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @src_odometer, @nw_odometer, @run_id, @now);
        IF @nw_txn IS NOT NULL AND @nw_txn > @wm_txn
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @src_txn, @nw_txn, @run_id, @now);

        TRUNCATE TABLE stg.asset_changed_keys;
        TRUNCATE TABLE stg.asset_snapshot;

        INSERT INTO etl.load_log (run_id, entity_name, proc_name, rows_inserted, rows_updated, rows_deleted,
                                  rows_quarantined, rows_affected, watermark_from, watermark_to, started_at, logged_at)
        VALUES (@run_id, @entity_name, @proc_name, 0, @rows_merged, 0,
                0, @rows_merged, @wm_odometer, COALESCE(@nw_odometer, @wm_odometer), @started_at, SYSUTCDATETIME());

        COMMIT TRANSACTION;

        SELECT @rows_merged AS rows_affected, @keys AS changed_keys;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
