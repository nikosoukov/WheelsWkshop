-- Writeback status (run against the writeback database: sqldb_writeback in Fabric or on Azure SQL).
-- One row per entity: watermark, last run, target totals vs Bronze control totals, parity flag.
SELECT entity_name, last_bronze_version, last_run, last_status, last_ended_at_utc,
       rows_inserted, rows_updated, rows_deleted, active_rows, deleted_rows, sum_amount,
       src_bronze_version, src_active_rows, src_sum_amount, parity_ok, last_message
FROM wb.v_writeback_status;

-- Last 20 runs (Succeeded / Failed / NoChange) with duration
SELECT TOP (20) run_id, entity_name, status, started_at_utc,
       DATEDIFF(SECOND, started_at_utc, ended_at_utc) AS duration_s,
       from_version, to_version, rows_staged, rows_inserted, rows_updated, rows_deleted, rows_unchanged, message
FROM wb.writeback_run
ORDER BY run_log_id DESC;

-- Failures in the last 24 hours (alert candidate)
SELECT run_id, entity_name, started_at_utc, message
FROM wb.writeback_run
WHERE status = 'Failed' AND started_at_utc >= DATEADD(HOUR, -24, SYSUTCDATETIME())
ORDER BY run_log_id DESC;
