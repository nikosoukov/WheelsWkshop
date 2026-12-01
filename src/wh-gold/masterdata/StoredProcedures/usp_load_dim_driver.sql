-- =============================================================================
-- masterdata.usp_load_dim_driver  (SCD1, CDC-aware). Same unit-of-work contract
-- as usp_load_dim_client. driver_name is masked for SQL consumers (DDM).
-- =============================================================================
CREATE PROCEDURE [masterdata].[usp_load_dim_driver]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name   varchar(128) = 'masterdata.dim_driver';
    DECLARE @proc_name     varchar(256) = 'masterdata.usp_load_dim_driver';
    DECLARE @source_object varchar(256) = 'lh_silver_sc.dbo.driver';
    DECLARE @started_at    datetime2(6) = SYSUTCDATETIME();
    DECLARE @now           datetime2(6) = SYSUTCDATETIME();
    DECLARE @wm            datetime2(6);
    DECLARE @new_wm        datetime2(6);
    DECLARE @rows_merged   bigint = 0;
    DECLARE @rows_deleted  bigint = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @wm = MAX(last_watermark)
        FROM etl.watermark
        WHERE entity_name = @entity_name AND source_object = @source_object;
        SET @wm = COALESCE(@wm, CAST('1900-01-01' AS datetime2(6)));

        TRUNCATE TABLE stg.driver;

        INSERT INTO stg.driver (driver_bk, client_bk, driver_name, license_state,
                                is_deleted, row_hash, commit_version, commit_ts)
        SELECT x.driver_bk, x.client_bk, x.driver_name, x.license_state,
               x.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(ISNULL(x.client_bk, '~'), '|', ISNULL(x.driver_name, '~'), '|',
                                                 ISNULL(x.license_state, '~'))) AS varbinary(32)),
               x.commit_version, x.commit_ts
        FROM (
            SELECT CAST(d.driver_bk     AS varchar(20))  AS driver_bk,
                   CAST(d.client_bk     AS varchar(20))  AS client_bk,
                   CAST(d.driver_name   AS varchar(100)) AS driver_name,
                   CAST(d.license_state AS char(2))      AS license_state,
                   CAST(CASE WHEN d._change_type = 'delete' OR d._is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                   d._commit_version   AS commit_version,
                   d._commit_timestamp AS commit_ts,
                   ROW_NUMBER() OVER (PARTITION BY d.driver_bk
                                      ORDER BY d._commit_version DESC, d._commit_timestamp DESC) AS rn
            FROM lh_silver_sc.dbo.driver AS d
            WHERE d._commit_timestamp > @wm
              AND d._change_type IN ('insert', 'update_postimage', 'delete')
              AND d.driver_bk IS NOT NULL
        ) AS x
        WHERE x.rn = 1;

        SELECT @rows_deleted = COUNT_BIG(*) FROM stg.driver WHERE is_deleted = 1;

        MERGE masterdata.dim_driver AS t
        USING stg.driver AS s
           ON t.driver_bk = s.driver_bk
        WHEN MATCHED AND (ISNULL(t.row_hash, 0x00) <> s.row_hash OR t.is_deleted <> s.is_deleted) THEN
            UPDATE SET t.client_bk        = s.client_bk,
                       t.driver_name      = s.driver_name,
                       t.license_state    = s.license_state,
                       t.row_hash         = s.row_hash,
                       t.is_deleted       = s.is_deleted,
                       t.source_commit_ts = s.commit_ts,
                       t.updated_run_id   = @run_id,
                       t.updated_at       = @now
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (driver_bk, client_bk, driver_name, license_state, row_hash, is_deleted,
                    source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
            VALUES (s.driver_bk, s.client_bk, s.driver_name, s.license_state, s.row_hash, s.is_deleted,
                    s.commit_ts, @run_id, @run_id, @now, @now);
        SET @rows_merged = @@ROWCOUNT;

        EXEC etl.usp_check_test_hook @proc_name = @proc_name, @fail_point = 'before_commit';

        SELECT @new_wm = MAX(commit_ts) FROM stg.driver;
        IF @new_wm IS NOT NULL AND @new_wm > @wm
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @source_object, @new_wm, @run_id, @now);

        TRUNCATE TABLE stg.driver;

        INSERT INTO etl.load_log (run_id, entity_name, proc_name, rows_inserted, rows_updated, rows_deleted,
                                  rows_quarantined, rows_affected, watermark_from, watermark_to, started_at, logged_at)
        VALUES (@run_id, @entity_name, @proc_name, 0, @rows_merged, @rows_deleted,
                0, @rows_merged, @wm, COALESCE(@new_wm, @wm), @started_at, SYSUTCDATETIME());

        COMMIT TRANSACTION;

        SELECT @rows_merged AS rows_affected;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END
GO
