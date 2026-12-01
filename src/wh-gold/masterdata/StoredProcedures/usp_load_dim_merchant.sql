-- =============================================================================
-- masterdata.usp_load_dim_merchant  (SCD1, CDC-aware, incremental MERGE)
-- For a full rebuild see masterdata.usp_rebuild_dim_merchant_ctas.
-- =============================================================================
CREATE PROCEDURE [masterdata].[usp_load_dim_merchant]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name   varchar(128) = 'masterdata.dim_merchant';
    DECLARE @proc_name     varchar(256) = 'masterdata.usp_load_dim_merchant';
    DECLARE @source_object varchar(256) = 'lh_silver_sc.dbo.merchant';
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

        TRUNCATE TABLE stg.merchant;

        INSERT INTO stg.merchant (merchant_bk, merchant_name, brand, city, state, is_in_network,
                                  is_deleted, row_hash, commit_version, commit_ts)
        SELECT x.merchant_bk, x.merchant_name, x.brand, x.city, x.state, x.is_in_network,
               x.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(ISNULL(x.merchant_name, '~'), '|', ISNULL(x.brand, '~'), '|',
                                                 ISNULL(x.city, '~'), '|', ISNULL(x.state, '~'), '|',
                                                 CAST(x.is_in_network AS char(1)))) AS varbinary(32)),
               x.commit_version, x.commit_ts
        FROM (
            SELECT CAST(m.merchant_bk   AS varchar(20))  AS merchant_bk,
                   CAST(m.merchant_name AS varchar(100)) AS merchant_name,
                   CAST(m.brand         AS varchar(50))  AS brand,
                   CAST(m.city          AS varchar(60))  AS city,
                   CAST(m.state         AS char(2))      AS state,
                   CAST(ISNULL(m.is_in_network, 0) AS bit) AS is_in_network,
                   CAST(CASE WHEN m._change_type = 'delete' OR m._is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                   m._commit_version   AS commit_version,
                   m._commit_timestamp AS commit_ts,
                   ROW_NUMBER() OVER (PARTITION BY m.merchant_bk
                                      ORDER BY m._commit_version DESC, m._commit_timestamp DESC) AS rn
            FROM lh_silver_sc.dbo.merchant AS m
            WHERE m._commit_timestamp > @wm
              AND m._change_type IN ('insert', 'update_postimage', 'delete')
              AND m.merchant_bk IS NOT NULL
        ) AS x
        WHERE x.rn = 1;

        SELECT @rows_deleted = COUNT_BIG(*) FROM stg.merchant WHERE is_deleted = 1;

        MERGE masterdata.dim_merchant AS t
        USING stg.merchant AS s
           ON t.merchant_bk = s.merchant_bk
        WHEN MATCHED AND (ISNULL(t.row_hash, 0x00) <> s.row_hash OR t.is_deleted <> s.is_deleted) THEN
            UPDATE SET t.merchant_name    = s.merchant_name,
                       t.brand            = s.brand,
                       t.city             = s.city,
                       t.state            = s.state,
                       t.is_in_network    = s.is_in_network,
                       t.row_hash         = s.row_hash,
                       t.is_deleted       = s.is_deleted,
                       t.source_commit_ts = s.commit_ts,
                       t.updated_run_id   = @run_id,
                       t.updated_at       = @now
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (merchant_bk, merchant_name, brand, city, state, is_in_network, row_hash, is_deleted,
                    source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
            VALUES (s.merchant_bk, s.merchant_name, s.brand, s.city, s.state, s.is_in_network, s.row_hash, s.is_deleted,
                    s.commit_ts, @run_id, @run_id, @now, @now);
        SET @rows_merged = @@ROWCOUNT;

        EXEC etl.usp_check_test_hook @proc_name = @proc_name, @fail_point = 'before_commit';

        SELECT @new_wm = MAX(commit_ts) FROM stg.merchant;
        IF @new_wm IS NOT NULL AND @new_wm > @wm
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @source_object, @new_wm, @run_id, @now);

        TRUNCATE TABLE stg.merchant;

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
