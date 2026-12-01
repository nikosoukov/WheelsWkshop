-- =============================================================================
-- masterdata.usp_rebuild_dim_merchant_ctas  (full rebuild: CTAS + validate + swap)
--
-- Pattern: rebuild a dimension side-by-side, validate it, then swap it in with
-- sp_rename and drop the old copy - while PRESERVING surrogate keys that facts
-- already reference.
--
-- GOTCHA (documented on purpose): CREATE TABLE AS SELECT / SELECT...INTO only
-- inherits the IDENTITY property when the identity column is selected directly
-- from a single table. As soon as the SELECT has a JOIN, an expression or an
-- aggregate, the new column is a plain BIGINT. Our projection joins Silver to the
-- existing dimension, so the CTAS output (stg.dim_merchant_rebuild_src) has NO
-- identity. We therefore create the new table explicitly with BIGINT IDENTITY,
-- insert the existing keys with IDENTITY_INSERT, reseed with DBCC CHECKIDENT,
-- and only then let IDENTITY generate keys for brand-new merchants.
--
-- Phase 1 (one transaction): CTAS projection + explicit IDENTITY target + carry keys.
-- DBCC CHECKIDENT (RESEED) between the phases (no custom reseed value in Fabric).
-- Phase 2 (one transaction): new keys, validation, sp_rename swap, drop old,
--                            re-add the NOT ENFORCED primary key, watermark, log.
-- Not run by the orchestrator by default: switch ctl.entity.load_pattern to
-- 'full_rebuild' and target_proc to this proc for masterdata.dim_merchant to use it.
-- =============================================================================
CREATE PROCEDURE [masterdata].[usp_rebuild_dim_merchant_ctas]
    @run_id varchar(64)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @entity_name   varchar(128) = 'masterdata.dim_merchant';
    DECLARE @proc_name     varchar(256) = 'masterdata.usp_rebuild_dim_merchant_ctas';
    DECLARE @source_object varchar(256) = 'lh_silver_sc.dbo.merchant';
    DECLARE @started_at    datetime2(6) = SYSUTCDATETIME();
    DECLARE @now           datetime2(6) = SYSUTCDATETIME();
    DECLARE @wm            datetime2(6);
    DECLARE @new_wm        datetime2(6);
    DECLARE @old_rows      bigint;
    DECLARE @new_rows      bigint;
    DECLARE @distinct_sk   bigint;
    DECLARE @distinct_bk   bigint;
    DECLARE @unknown_rows  bigint;
    DECLARE @msg           varchar(2048);

    SELECT @wm = MAX(last_watermark)
    FROM etl.watermark
    WHERE entity_name = @entity_name AND source_object = @source_object;
    SET @wm = COALESCE(@wm, CAST('1900-01-01' AS datetime2(6)));

    ---------------------------------------------------------------------------
    -- Phase 1
    ---------------------------------------------------------------------------
    BEGIN TRY
        BEGIN TRANSACTION;

        DROP TABLE IF EXISTS stg.dim_merchant_rebuild_src;
        DROP TABLE IF EXISTS masterdata.dim_merchant_new;

        -- (1) CTAS: recompute every merchant from the full Silver history
        --     (latest image per key) and attach the existing surrogate key.
        CREATE TABLE stg.dim_merchant_rebuild_src
        AS
        SELECT x.merchant_bk,
               x.merchant_name,
               x.brand,
               x.city,
               x.state,
               x.is_in_network,
               x.is_deleted,
               CAST(HASHBYTES('SHA2_256', CONCAT(ISNULL(x.merchant_name, '~'), '|', ISNULL(x.brand, '~'), '|',
                                                 ISNULL(x.city, '~'), '|', ISNULL(x.state, '~'), '|',
                                                 CAST(x.is_in_network AS char(1)))) AS varbinary(32)) AS row_hash,
               x.commit_ts,
               d.merchant_sk     AS existing_sk,          -- plain BIGINT here: IDENTITY is NOT inherited (join)
               d.inserted_run_id AS existing_inserted_run_id,
               d.inserted_at     AS existing_inserted_at
        FROM (
            SELECT CAST(m.merchant_bk   AS varchar(20))  AS merchant_bk,
                   CAST(m.merchant_name AS varchar(100)) AS merchant_name,
                   CAST(m.brand         AS varchar(50))  AS brand,
                   CAST(m.city          AS varchar(60))  AS city,
                   CAST(m.state         AS char(2))      AS state,
                   CAST(ISNULL(m.is_in_network, 0) AS bit) AS is_in_network,
                   CAST(CASE WHEN m._change_type = 'delete' OR m._is_deleted = 1 THEN 1 ELSE 0 END AS bit) AS is_deleted,
                   m._commit_timestamp AS commit_ts,
                   ROW_NUMBER() OVER (PARTITION BY m.merchant_bk
                                      ORDER BY m._commit_version DESC, m._commit_timestamp DESC) AS rn
            FROM lh_silver_sc.dbo.merchant AS m
            WHERE m._change_type IN ('insert', 'update_postimage', 'delete')
              AND m.merchant_bk IS NOT NULL
        ) AS x
        LEFT JOIN masterdata.dim_merchant AS d
               ON d.merchant_bk = x.merchant_bk
        WHERE x.rn = 1;

        -- (2) Explicit target WITH the IDENTITY property.
        CREATE TABLE masterdata.dim_merchant_new
        (
            merchant_sk      bigint IDENTITY NOT NULL,
            merchant_bk      varchar(20)   NOT NULL,
            merchant_name    varchar(100)  NULL,
            brand            varchar(50)   NULL,
            city             varchar(60)   NULL,
            state            char(2)       NULL,
            is_in_network    bit           NOT NULL,
            row_hash         varbinary(32) NULL,
            is_deleted       bit           NOT NULL,
            source_commit_ts datetime2(6)  NULL,
            inserted_run_id  varchar(64)   NOT NULL,
            updated_run_id   varchar(64)   NOT NULL,
            inserted_at      datetime2(6)  NOT NULL,
            updated_at       datetime2(6)  NOT NULL
        );

        -- (3) Keep every existing surrogate key (facts reference them).
        SET IDENTITY_INSERT masterdata.dim_merchant_new ON;

        INSERT INTO masterdata.dim_merchant_new (merchant_sk, merchant_bk, merchant_name, brand, city, state,
                                                 is_in_network, row_hash, is_deleted, source_commit_ts,
                                                 inserted_run_id, updated_run_id, inserted_at, updated_at)
        SELECT s.existing_sk, s.merchant_bk, s.merchant_name, s.brand, s.city, s.state,
               s.is_in_network, s.row_hash, s.is_deleted, s.commit_ts,
               s.existing_inserted_run_id, @run_id, s.existing_inserted_at, @now
        FROM stg.dim_merchant_rebuild_src AS s
        WHERE s.existing_sk IS NOT NULL;

        -- Rows no longer present in Silver (including the -1 Unknown member) are carried as-is.
        INSERT INTO masterdata.dim_merchant_new (merchant_sk, merchant_bk, merchant_name, brand, city, state,
                                                 is_in_network, row_hash, is_deleted, source_commit_ts,
                                                 inserted_run_id, updated_run_id, inserted_at, updated_at)
        SELECT d.merchant_sk, d.merchant_bk, d.merchant_name, d.brand, d.city, d.state,
               d.is_in_network, d.row_hash, d.is_deleted, d.source_commit_ts,
               d.inserted_run_id, d.updated_run_id, d.inserted_at, d.updated_at
        FROM masterdata.dim_merchant AS d
        WHERE NOT EXISTS (SELECT 1 FROM stg.dim_merchant_rebuild_src AS s WHERE s.merchant_bk = d.merchant_bk);

        SET IDENTITY_INSERT masterdata.dim_merchant_new OFF;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;

    -- After explicit inserts, reseed so generated keys cannot collide with carried keys.
    DBCC CHECKIDENT ('masterdata.dim_merchant_new', RESEED);

    ---------------------------------------------------------------------------
    -- Phase 2
    ---------------------------------------------------------------------------
    BEGIN TRY
        BEGIN TRANSACTION;

        -- (4) Brand-new merchants get IDENTITY-generated keys.
        INSERT INTO masterdata.dim_merchant_new (merchant_bk, merchant_name, brand, city, state,
                                                 is_in_network, row_hash, is_deleted, source_commit_ts,
                                                 inserted_run_id, updated_run_id, inserted_at, updated_at)
        SELECT s.merchant_bk, s.merchant_name, s.brand, s.city, s.state,
               s.is_in_network, s.row_hash, s.is_deleted, s.commit_ts,
               @run_id, @run_id, @now, @now
        FROM stg.dim_merchant_rebuild_src AS s
        WHERE s.existing_sk IS NULL;

        -- (5) Validate before swapping.
        SELECT @old_rows = COUNT_BIG(*) FROM masterdata.dim_merchant;
        SELECT @new_rows     = COUNT_BIG(*),
               @distinct_sk  = COUNT_BIG(DISTINCT merchant_sk),
               @distinct_bk  = COUNT_BIG(DISTINCT merchant_bk),
               @unknown_rows = SUM(CASE WHEN merchant_sk = -1 THEN 1 ELSE 0 END)
        FROM masterdata.dim_merchant_new;

        IF @new_rows < @old_rows
           OR @distinct_sk <> @new_rows
           OR @distinct_bk <> @new_rows
           OR ISNULL(@unknown_rows, 0) <> 1
        BEGIN
            SET @msg = CONCAT('dim_merchant rebuild validation failed: old_rows=', @old_rows,
                              ' new_rows=', @new_rows, ' distinct_sk=', @distinct_sk,
                              ' distinct_bk=', @distinct_bk, ' unknown_rows=', ISNULL(@unknown_rows, 0));
            THROW 51010, @msg, 1;
        END

        SELECT @new_wm = MAX(commit_ts) FROM stg.dim_merchant_rebuild_src;

        -- (6) Swap. Grants on the table object would be lost with the old table:
        --     this kit grants at SCHEMA level only, so nothing needs re-applying.
        EXEC sp_rename 'masterdata.dim_merchant', 'dim_merchant_old';
        EXEC sp_rename 'masterdata.dim_merchant_new', 'dim_merchant';
        DROP TABLE masterdata.dim_merchant_old;
        ALTER TABLE masterdata.dim_merchant
            ADD CONSTRAINT PK_dim_merchant PRIMARY KEY NONCLUSTERED (merchant_sk) NOT ENFORCED;
        DROP TABLE stg.dim_merchant_rebuild_src;

        IF @new_wm IS NOT NULL AND @new_wm > @wm
            INSERT INTO etl.watermark (entity_name, source_object, last_watermark, last_run_id, updated_at)
            VALUES (@entity_name, @source_object, @new_wm, @run_id, @now);

        INSERT INTO etl.load_log (run_id, entity_name, proc_name, rows_inserted, rows_updated, rows_deleted,
                                  rows_quarantined, rows_affected, watermark_from, watermark_to, started_at, logged_at)
        VALUES (@run_id, @entity_name, @proc_name, @new_rows - @old_rows, @old_rows, 0,
                0, @new_rows, @wm, COALESCE(@new_wm, @wm), @started_at, SYSUTCDATETIME());

        COMMIT TRANSACTION;

        SELECT @new_rows AS rows_affected;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        DROP TABLE IF EXISTS masterdata.dim_merchant_new;
        DROP TABLE IF EXISTS stg.dim_merchant_rebuild_src;
        THROW;
    END CATCH;
END
GO
