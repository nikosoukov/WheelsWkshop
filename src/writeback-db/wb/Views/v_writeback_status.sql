-- One row per entity: watermark, last run, target totals vs the Bronze control totals of the last run that
-- recorded them. parity_ok = 1 when active rows, SUM(amount) and the row-hash checksum all match.
CREATE VIEW [wb].[v_writeback_status]
AS
WITH last_run AS (
    SELECT r.*, ROW_NUMBER() OVER (PARTITION BY r.entity_name ORDER BY r.run_log_id DESC) AS rn
    FROM wb.writeback_run AS r
),
last_totals AS (
    SELECT r.*, ROW_NUMBER() OVER (PARTITION BY r.entity_name ORDER BY r.run_log_id DESC) AS rn
    FROM wb.writeback_run AS r
    WHERE r.src_active_rows IS NOT NULL
),
tgt AS (
    SELECT CAST('fuel_transaction' AS varchar(128)) AS entity_name,
           SUM(CAST(CASE WHEN f.is_deleted = 0 THEN 1 ELSE 0 END AS bigint))                              AS active_rows,
           SUM(CAST(CASE WHEN f.is_deleted = 1 THEN 1 ELSE 0 END AS bigint))                              AS deleted_rows,
           CAST(SUM(CASE WHEN f.is_deleted = 0 THEN f.amount END) AS decimal(18,2))                       AS sum_amount,
           SUM(CASE WHEN f.is_deleted = 0 THEN CAST(SUBSTRING(f.row_hash, 1, 4) AS bigint) END)           AS hash_checksum
    FROM wb.fuel_transaction AS f
)
SELECT e.entity_name,
       e.source_table,
       w.last_bronze_version,
       w.last_run_id,
       w.updated_at_utc        AS watermark_updated_at_utc,
       lr.run_id               AS last_run,
       lr.status               AS last_status,
       lr.ended_at_utc         AS last_ended_at_utc,
       lr.rows_inserted, lr.rows_updated, lr.rows_deleted, lr.rows_unchanged,
       lr.message              AS last_message,
       t.active_rows, t.deleted_rows, t.sum_amount, t.hash_checksum,
       lt.src_bronze_version, lt.src_active_rows, lt.src_sum_amount, lt.src_hash_checksum,
       CAST(CASE WHEN lt.src_active_rows IS NULL THEN NULL
                 WHEN t.active_rows = lt.src_active_rows
                  AND ISNULL(t.sum_amount, 0) = ISNULL(lt.src_sum_amount, 0)
                  AND ISNULL(t.hash_checksum, 0) = ISNULL(lt.src_hash_checksum, 0) THEN 1 ELSE 0 END AS bit) AS parity_ok
FROM wb.writeback_entity AS e
LEFT JOIN wb.writeback_watermark AS w ON w.entity_name = e.entity_name
LEFT JOIN last_run AS lr ON lr.entity_name = e.entity_name AND lr.rn = 1
LEFT JOIN last_totals AS lt ON lt.entity_name = e.entity_name AND lt.rn = 1
LEFT JOIN tgt AS t ON t.entity_name = e.entity_name;
GO
