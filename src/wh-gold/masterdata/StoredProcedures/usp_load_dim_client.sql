-- =============================================================================
-- masterdata.usp_load_dim_client  (SCD1, CDC-aware)
-- One atomic unit: stage -> MERGE -> advance own watermark -> truncate stg -> log.
-- Re-runnable: a re-run finds nothing beyond the watermark; a replayed row with the
-- same row_hash is a no-op. Never deletes physically.
-- =============================================================================
CREATE PROCEDURE [masterdata].[usp_load_dim_client]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name   varchar(128) = 'masterdata.dim_client';
    DECLARE @proc_name     varchar(256) = 'masterdata.usp_load_dim_client';
    DECLARE @source_object varchar(256) = 'lh_silver_sc.dbo.client';
    DECLARE @started_at    datetime2(6) = SYSUTCDATETIME();
    DECLARE @now           datetime2(6) = SYSUTCDATETIME();
    DECLARE @wm            datetime2(6);
    DECLARE @new_wm        datetime2(6);
    DECLARE @rows_merged   bigint = 0;
    DECLARE @rows_staged   bigint = 0;
    DECLARE @rows_deleted  bigint = 0;

    BEGIN TRY
        BEGIN TRANSACTION;

        SELECT @wm = MAX(last_watermark)
        FROM etl.watermark
        WHERE entity_name = @entity_name AND source_object = @source_object;
        SET @wm = COALESCE(@wm, CAST('1900-01-01' AS datetime2(6)));

        TRUNCATE TABLE stg.client;

        -- Latest image per business key since the watermark; pre-images ignored.
        INSERT INTO stg.client (client_bk, client_name, industry, hq_state, account_tier,
                                is_deleted, row_hash, commit_version, commit_ts)
        SELECT x.client_bk, x.client_name, x.industry, x.hq_state, x.account_tier,
               x.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(ISNULL(x.client_name, '~'), '|', ISNULL(x.industry, '~'), '|',
                                                 ISNULL(x.hq_state, '~'), '|', ISNULL(x.account_tier, '~'))) AS varbinary(32)),
               x.commit_version, x.commit_ts
        FROM (
            SELECT CAST(c.client_bk    AS varchar(20))  AS client_bk,
                   CAST(c.client_name  AS varchar(100)) AS client_name,
                   CAST(c.industry     AS varchar(50))  AS industry,
                   CAST(c.hq_state     AS char(2))      AS hq_state,
                   CAST(c.account_tier AS varchar(20))  AS account_tier,
                   CAST(CASE WHEN c._change_type = 'delete' OR c._is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                   c._commit_version   AS commit_version,
                   c._commit_timestamp AS commit_ts,
                   ROW_NUMBER() OVER (PARTITION BY c.client_bk
                                      ORDER BY c._commit_version DESC, c._commit_timestamp DESC) AS rn
            FROM lh_silver_sc.dbo.client AS c
            WHERE c._commit_timestamp > @wm
              AND c._change_type IN ('insert', 'update_postimage', 'delete')
              AND c.client_bk IS NOT NULL
        ) AS x
        WHERE x.rn = 1;
        SET @rows_staged = @@ROWCOUNT;

        SELECT @rows_deleted = COUNT_BIG(*) FROM stg.client WHERE is_deleted = 1;

        MERGE masterdata.dim_client AS t
        USING stg.client AS s
           ON t.client_bk = s.client_bk
        WHEN MATCHED AND (ISNULL(t.row_hash, 0x00) <> s.row_hash OR t.is_deleted <> s.is_deleted) THEN
            UPDATE SET t.client_name      = s.client_name,
                       t.industry         = s.industry,
                       t.hq_state         = s.hq_state,
                       t.account_tier     = s.account_tier,
                       t.row_hash         = s.row_hash,
                       t.is_deleted       = s.is_deleted,
                       t.source_commit_ts = s.commit_ts,
                       t.updated_run_id   = @run_id,
                       t.updated_at       = @now
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (client_bk, client_name, industry, hq_state, account_tier, row_hash, is_deleted,
                    source_commit_ts, inserted_run_id, updated_run_id, inserted_at, updated_at)
            VALUES (s.client_bk, s.client_name, s.industry, s.hq_state, s.account_tier, s.row_hash, s.is_deleted,
                    s.commit_ts, @run_id, @run_id, @now, @now);
        SET @rows_merged = @@ROWCOUNT;

        EXEC etl.usp_check_test_hook @proc_name = @proc_name, @fail_point = 'before_commit';

        SELECT @new_wm = MAX(commit_ts) FROM stg.client;
        IF @new_wm IS NOT NULL AND @new_wm > @wm
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @source_object, @new_wm, @run_id, @now);

        TRUNCATE TABLE stg.client;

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
