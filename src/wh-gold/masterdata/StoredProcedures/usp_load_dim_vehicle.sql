-- =============================================================================
-- masterdata.usp_load_dim_vehicle  (SCD2 by row_hash, CDC-aware)
--   * picks Silver rows with _commit_timestamp > watermark and
--     _change_type IN ('insert','update_postimage','delete'); pre-images ignored
--   * keeps the latest image per business key (ROW_NUMBER over _commit_version DESC)
--   * changed attributes  -> expire current row, insert new current version
--   * delete              -> expire current row and flag it is_deleted = 1
--   * unchanged row_hash  -> no-op (idempotent re-runs / replays)
-- One atomic unit (BEGIN TRAN ... COMMIT); watermark advances in the same unit.
-- =============================================================================
CREATE PROCEDURE [masterdata].[usp_load_dim_vehicle]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name   varchar(128) = 'masterdata.dim_vehicle';
    DECLARE @proc_name     varchar(256) = 'masterdata.usp_load_dim_vehicle';
    DECLARE @source_object varchar(256) = 'lh_silver_sc.dbo.vehicle';
    DECLARE @started_at    datetime2(6) = SYSUTCDATETIME();
    DECLARE @now           datetime2(6) = SYSUTCDATETIME();
    DECLARE @end_of_time   datetime2(6) = CAST('9999-12-31 00:00:00' AS datetime2(6));
    DECLARE @wm            datetime2(6);
    DECLARE @new_wm        datetime2(6);
    DECLARE @rows_expired  bigint = 0;
    DECLARE @rows_inserted bigint = 0;
    DECLARE @rows_deleted  bigint = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @wm = MAX(last_watermark)
        FROM etl.watermark
        WHERE entity_name = @entity_name AND source_object = @source_object;
        SET @wm = COALESCE(@wm, CAST('1900-01-01' AS datetime2(6)));

        TRUNCATE TABLE stg.vehicle;

        INSERT INTO stg.vehicle (vehicle_bk, client_bk, vin, make, model, model_year, fuel_type, status,
                                 is_deleted, row_hash, commit_version, commit_ts)
        SELECT x.vehicle_bk, x.client_bk, x.vin, x.make, x.model, x.model_year, x.fuel_type, x.status,
               x.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(ISNULL(x.client_bk, '~'), '|', ISNULL(x.vin, '~'), '|',
                                                 ISNULL(x.make, '~'), '|', ISNULL(x.model, '~'), '|',
                                                 ISNULL(CAST(x.model_year AS varchar(10)), '~'), '|',
                                                 ISNULL(x.fuel_type, '~'), '|', ISNULL(x.status, '~'))) AS varbinary(32)),
               x.commit_version, x.commit_ts
        FROM (
            SELECT CAST(v.vehicle_bk AS varchar(20)) AS vehicle_bk,
                   CAST(v.client_bk  AS varchar(20)) AS client_bk,
                   CAST(v.vin        AS varchar(17)) AS vin,
                   CAST(v.make       AS varchar(30)) AS make,
                   CAST(v.model      AS varchar(40)) AS model,
                   v.model_year                      AS model_year,
                   CAST(v.fuel_type  AS varchar(20)) AS fuel_type,
                   CAST(v.status     AS varchar(20)) AS status,
                   CAST(CASE WHEN v._change_type = 'delete' OR v._is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                   v._commit_version   AS commit_version,
                   v._commit_timestamp AS commit_ts,
                   ROW_NUMBER() OVER (PARTITION BY v.vehicle_bk
                                      ORDER BY v._commit_version DESC, v._commit_timestamp DESC) AS rn
            FROM lh_silver_sc.dbo.vehicle AS v
            WHERE v._commit_timestamp > @wm
              AND v._change_type IN ('insert', 'update_postimage', 'delete')
              AND v.vehicle_bk IS NOT NULL
        ) AS x
        WHERE x.rn = 1;

        -- 1) Expire current rows whose attributes changed or that were deleted.
        UPDATE d
           SET d.effective_to   = s.commit_ts,
               d.is_current     = 0,
               d.is_deleted     = s.is_deleted,
               d.updated_run_id = @run_id,
               d.updated_at     = @now
          FROM masterdata.dim_vehicle AS d
          JOIN stg.vehicle AS s
            ON s.vehicle_bk = d.vehicle_bk
         WHERE d.is_current = 1
           AND (s.is_deleted = 1 OR ISNULL(d.row_hash, 0x00) <> s.row_hash);
        SET @rows_expired = @@ROWCOUNT;

        SELECT @rows_deleted = COUNT_BIG(*) FROM stg.vehicle WHERE is_deleted = 1;

        -- 2) Insert a new current version for new keys and changed keys.
        INSERT INTO masterdata.dim_vehicle (vehicle_bk, client_bk, vin, make, model, model_year, fuel_type, status,
                                            row_hash, effective_from, effective_to, is_current, is_deleted,
                                            inserted_run_id, updated_run_id, inserted_at, updated_at)
        SELECT s.vehicle_bk, s.client_bk, s.vin, s.make, s.model, s.model_year, s.fuel_type, s.status,
               s.row_hash, s.commit_ts, @end_of_time, 1, 0,
               @run_id, @run_id, @now, @now
        FROM stg.vehicle AS s
        WHERE s.is_deleted = 0
          AND NOT EXISTS (SELECT 1
                          FROM masterdata.dim_vehicle AS d
                          WHERE d.vehicle_bk = s.vehicle_bk
                            AND d.is_current = 1);
        SET @rows_inserted = @@ROWCOUNT;

        EXEC etl.usp_check_test_hook @proc_name = @proc_name, @fail_point = 'before_commit';

        SELECT @new_wm = MAX(commit_ts) FROM stg.vehicle;
        IF @new_wm IS NOT NULL AND @new_wm > @wm
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @source_object, @new_wm, @run_id, @now);

        TRUNCATE TABLE stg.vehicle;

        INSERT INTO etl.load_log (run_id, entity_name, proc_name, rows_inserted, rows_updated, rows_deleted,
                                  rows_quarantined, rows_affected, watermark_from, watermark_to, started_at, logged_at)
        VALUES (@run_id, @entity_name, @proc_name, @rows_inserted, @rows_expired, @rows_deleted,
                0, @rows_inserted + @rows_expired, @wm, COALESCE(@new_wm, @wm), @started_at, SYSUTCDATETIME());

        COMMIT TRANSACTION;

        SELECT @rows_inserted + @rows_expired AS rows_affected;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
