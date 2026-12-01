/* =====================================================================================================================
   D10 - Writeback Bronze -> SQL : live T-SQL, in order. Synthetic data. Paste into the SQL editor of sqldb_writeback
   (SQL database in Fabric) or SSMS / VS Code on the Azure SQL Hyperscale database. Select ONE step block and run it.
   Step numbers = docs/RUNBOOK.md D10 steps 1-8. Expected results: demos/D10/expected_output.md.
   Run ids typed into the notebook's run_id parameter: D10-R1, D10-FAIL, D10-R2, D10-R3.
   ===================================================================================================================== */

-- STEP 1 - Bronze (Spark, not T-SQL): demos/D10/d10_bronze_checks.sql cells 1a-1c in a notebook attached to lh_bronze.
--          Expect: version 1 = 50,000 rows, delta.enableChangeDataFeed = true.

-- STEP 2 - Before run 1: metadata row, watermark -1, empty target ------------------------------------------------------
SELECT entity_name, source_table, key_columns, staging_table, target_table, merge_proc, is_active
FROM wb.writeback_entity;

SELECT entity_name, last_bronze_version, last_run_id, updated_at_utc
FROM wb.writeback_watermark;                                    -- last_bronze_version = -1

SELECT COUNT_BIG(*) AS target_rows FROM wb.fuel_transaction;   -- 0

-- STEP 3 - After run 1 (notebook nb_writeback_bronze_to_sql, run_id = D10-R1) ---------------------------------------
SELECT run_id, status, from_version, to_version, rows_staged, rows_inserted, rows_updated, rows_deleted
FROM wb.writeback_run
WHERE run_id = 'D10-R1';                                        -- Succeeded, -1 -> 1, 50000 / 0 / 0

SELECT entity_name, last_bronze_version, last_status, active_rows, deleted_rows, sum_amount,
       src_active_rows, src_sum_amount, parity_ok
FROM wb.v_writeback_status;                                     -- watermark 1, 50000 active, parity_ok = 1

SELECT TOP (5) transaction_id, vehicle_id, txn_ts, gallons, unit_price, amount, _bronze_version, _run_id
FROM wb.fuel_transaction
ORDER BY transaction_id;

-- STEP 4 - Bronze mutate (Spark): run nb_seed_bronze_fuel with batch = mutate; Bronze cells 4a-4d in
--          demos/D10/d10_bronze_checks.sql. The target does not move until the next writeback run:
SELECT last_bronze_version FROM wb.writeback_watermark;        -- still 1
SELECT COUNT_BIG(*) AS target_rows FROM wb.fuel_transaction;   -- still 50000

-- STEP 5 - After the injected failure (run_id = D10-FAIL, inject_failure = True) -------------------------------------
SELECT TOP (3) run_log_id, run_id, status, from_version, to_version, rows_inserted, rows_updated, rows_deleted, message
FROM wb.writeback_run
ORDER BY run_log_id DESC;                                       -- top row: D10-FAIL, Failed, 'Error 52099: Injected failure ...'

SELECT last_bronze_version, last_run_id FROM wb.writeback_watermark;   -- STILL 1 / D10-R1

SELECT COUNT_BIG(*) AS rows_with_failed_run_id
FROM wb.fuel_transaction
WHERE _run_id = 'D10-FAIL';                                     -- 0 (MERGE rolled back with the watermark)

-- STEP 6 - After run 2 (run_id = D10-R2) --------------------------------------------------------------------------------
SELECT run_id, status, from_version, to_version, rows_staged, rows_inserted, rows_updated, rows_deleted, rows_unchanged
FROM wb.writeback_run
WHERE run_id = 'D10-R2';                                        -- Succeeded, 1 -> 4, 165 staged: 30 / 120 / 15

SELECT transaction_id, amount, is_deleted, _bronze_version, _run_id, _loaded_at_utc
FROM wb.fuel_transaction
WHERE transaction_id = 'BT-0000407';                            -- amount +1.00, _bronze_version 3, _run_id D10-R2

SELECT TOP (5) transaction_id, amount, is_deleted, deleted_at_utc, _bronze_version
FROM wb.fuel_transaction
WHERE is_deleted = 1
ORDER BY transaction_id;                                        -- BT-0003013, BT-0006013, ... soft-deleted, version 4

SELECT COUNT_BIG(*) AS new_rows
FROM wb.fuel_transaction
WHERE transaction_id BETWEEN 'BT-0050001' AND 'BT-0050030';     -- 30 (inserted by run 2, Bronze version 2)

SELECT CASE WHEN is_deleted = 1 THEN 'soft-deleted' WHEN _run_id = 'D10-R2' THEN 'touched by run 2' ELSE 'unchanged' END AS bucket,
       COUNT_BIG(*) AS row_count
FROM wb.fuel_transaction
GROUP BY CASE WHEN is_deleted = 1 THEN 'soft-deleted' WHEN _run_id = 'D10-R2' THEN 'touched by run 2' ELSE 'unchanged' END;

-- STEP 7 - After run 3 (run_id = D10-R3, nothing new in Bronze) -------------------------------------------------------
SELECT run_id, status, from_version, to_version, rows_inserted, rows_updated, rows_deleted, message
FROM wb.writeback_run
WHERE run_id = 'D10-R3';                                        -- NoChange, 0 / 0 / 0

SELECT last_bronze_version, last_run_id FROM wb.writeback_watermark;   -- 4 / D10-R2

-- STEP 8 - Parity with Bronze (also run in a terminal:
--          python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10) -------------------
SELECT entity_name, last_bronze_version, last_status, active_rows, deleted_rows, sum_amount, hash_checksum,
       src_bronze_version, src_active_rows, src_sum_amount, src_hash_checksum, parity_ok
FROM wb.v_writeback_status;                                     -- 50015 / 15, target = Bronze v4, parity_ok = 1

SELECT COUNT_BIG(*) AS keys_total,
       COUNT(DISTINCT transaction_id) AS keys_distinct,
       SUM(CASE WHEN is_deleted = 0 THEN 1 ELSE 0 END) AS active_rows,
       SUM(CASE WHEN is_deleted = 1 THEN 1 ELSE 0 END) AS soft_deleted_rows
FROM wb.fuel_transaction;                                       -- 50030 / 50030 / 50015 / 15 - every key exactly once

SELECT run_id, status, from_version, to_version, rows_inserted, rows_updated, rows_deleted
FROM wb.writeback_run
ORDER BY run_log_id;                                            -- the whole story: R1, FAIL, R2, R3
