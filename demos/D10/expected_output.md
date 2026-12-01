# D10 — expected output, step by step

Use this when you have to **narrate** D10 (no tenant, a slow Spark session, or a network problem). Step numbers match `docs/RUNBOOK.md` D10 steps 1–8 and the `-- STEP n` labels in `d10_live_queries.sql` / `d10_bronze_checks.sql`. All data is synthetic.

**How sure are these numbers?**
- **By construction (exact):** every row count, version and watermark (50,000 · 30 / 120 / 15 · versions 0–4 · watermark -1 → 1 → 4).
- **Computed offline:** sums, checksums, sample rows and timestamps. They come from a Python port of the seed generator (Spark `xxhash64`, checked against the example in the Spark docs) and the row-hash formula. They were not produced on a tenant, so **confirm them in the QA rehearsal** and correct this page if they differ.
- **Placeholders:** `<server>`, `<database>` and timestamps depend on the environment.

Start state = "ready for D10": Bronze `lh_bronze.dbo.fuel_transaction` at version 1 with 50,000 rows and change data feed on; `sqldb_writeback` empty with the watermark at -1; the `pl_writeback` schedule disabled.

---

## 0 · Ready check (15:30) — `python demos/D10/d10_preflight.py --env DEV`

```text
D10 preflight - DEV
=====================================================================================
config/writeback.enabled                        GREEN  true
config/target_kind                              GREEN  fabric_sqldb
config/server+database                          GREEN  auto / auto (auto = sqldb_writeback in INGESTION-ENGINE)
config/identity_name                            GREEN  DEV-Shared-INGESTION-ENGINE
config/connections.notebook_workspace_identity  INFO   optional, not set (<DEV_CONN_WB_NOTEBOOK_WI_ID>) - does not block D10
config/connections.onprem_sql_gateway           INFO   optional, not set (<DEV_CONN_WB_ONPREM_SQL_ID>) - does not block D10
config/ingestion-writeback parameter.yml        GREEN  in sync, no placeholder for this environment
config/demo-ingestion parameter.yml             GREEN  in sync, no placeholder for this environment
config/resolved ids                             GREEN  INGESTION-ENGINE <workspace id>
config/INGESTION-ENGINE identity                GREEN  applicationId <workspace identity app id>
fabric/lh_bronze                                GREEN  Lakehouse deployed
fabric/nb_seed_bronze_fuel                      GREEN  Notebook deployed
fabric/nb_writeback_bronze_to_sql               GREEN  Notebook deployed
fabric/nb_d10_demo_driver                       GREEN  Notebook deployed
fabric/pl_writeback                             GREEN  DataPipeline deployed
fabric/sqldb_writeback                          GREEN  SQLDatabase deployed
fabric/pl_writeback schedule                    GREEN  1 schedule(s), all disabled
bronze/table exists                             GREEN  lh_bronze.dbo.fuel_transaction (<n> data files)
bronze/change data feed                         GREEN  delta.enableChangeDataFeed = true
bronze/latest version                           GREEN  1
bronze/rows                                     GREEN  50,000 (Delta log statistics; expected 50,000)
sql/connect                                     GREEN  fabric_sqldb: <database> @ <server>
sql/wb objects                                  GREEN  9 objects present
sql/wb.writeback_entity row                     GREEN  fuel_transaction active
sql/watermark                                   GREEN  -1
sql/wb.fuel_transaction rows                    GREEN  0
sql/wb.writeback_run rows                       GREEN  0
sql/identity user                               GREEN  [DEV-Shared-INGESTION-ENGINE] db_datareader, db_datawriter, EXECUTE wb, ALTER wb_stg
-------------------------------------------------------------------------------------
GREEN=26  RED=0  INFO=2  SKIP=0  ->  READY for D10
```

Exit code 0. Any `RED` means exit code 1; each red line says what to run (usually `d10_reset.py` or `d10_prepare.py --from <step>`). On Azure SQL Hyperscale there is no `fabric/sqldb_writeback` line (25 GREEN), and `sql/connect` shows `azure_sql: sqldb_writeback @ <server>.database.windows.net`.

---

## STEP 1 · Bronze before run 1 (Spark, `d10_bronze_checks.sql` cells 1a–1c)

**1a** `DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction`

| version | operation | key metric |
|---|---|---|
| 1 | WRITE (Append) | `numOutputRows` = 50000 |
| 0 | CREATE TABLE | — |

**1b** `SHOW TBLPROPERTIES … ('delta.enableChangeDataFeed')` → `delta.enableChangeDataFeed | true`

**1c** count → `row_count 50000 · first_key BT-0000001 · last_key BT-0050000 · sum_amount 4167783.71`

If the history has more versions (for example an `OPTIMIZE` from auto-compaction), the start state is wrong: run `d10_reset.py`. The preflight would already have shown `bronze/latest version` as RED.

---

## STEP 2 · SQL before run 1 (`d10_live_queries.sql` STEP 2)

| entity_name | source_table | key_columns | staging_table | target_table | merge_proc | is_active |
|---|---|---|---|---|---|---|
| fuel_transaction | lh_bronze.dbo.fuel_transaction | transaction_id | wb_stg.fuel_transaction | wb.fuel_transaction | wb.usp_merge_fuel_transaction | 1 |

- `wb.writeback_watermark` → `fuel_transaction | -1 | NULL | <timestamp>`
- `target_rows` → **0**

---

## STEP 3 · Run 1 — `nb_writeback_bronze_to_sql`, `run_id = D10-R1`

Exit JSON (the notebook prints it and passes it to `notebookutils.notebook.exit`):

```json
{
  "run_id": "D10-R1", "entity": "fuel_transaction", "target_kind": "fabric_sqldb",
  "server": "<server>", "database": "<database>",
  "watermark_before": -1, "bronze_latest_version": 1,
  "status": "Succeeded", "rows_staged": 50000, "rows_inserted": 50000, "rows_updated": 0, "rows_deleted": 0,
  "rows_unchanged": 0, "watermark_after": 1,
  "bronze_version": 1, "bronze_active_rows": 50000, "bronze_sum_amount": "4167783.71",
  "bronze_hash_checksum": 107454712437368
}
```

SQL (STEP 3):
- `wb.writeback_run WHERE run_id = 'D10-R1'` → `Succeeded | from -1 | to 1 | staged 50000 | ins 50000 | upd 0 | del 0`
- `wb.v_writeback_status` → `last_bronze_version 1 | last_status Succeeded | active_rows 50000 | deleted_rows 0 | sum_amount 4167783.71 | src_active_rows 50000 | src_sum_amount 4167783.71 | parity_ok 1`
- `TOP (5) … ORDER BY transaction_id` (amounts and `vehicle_id` computed offline; `txn_ts` shown in UTC):

| transaction_id | vehicle_id | txn_ts | gallons | unit_price | amount | _bronze_version | _run_id |
|---|---|---|---|---|---|---|---|
| BT-0000001 | VH-01200 | 2026-10-29 13:07:26 | 14.085 | 4.0755 | 57.40 | 1 | D10-R1 |
| BT-0000002 | VH-00951 | 2026-11-08 07:50:42 | 11.644 | 4.0065 | 46.65 | 1 | D10-R1 |
| BT-0000003 | VH-01285 | 2026-11-21 03:03:25 | 38.570 | 2.8632 | 110.43 | 1 | D10-R1 |
| BT-0000004 | VH-00361 | 2026-11-21 20:27:49 | 15.016 | 4.2921 | 64.45 | 1 | D10-R1 |
| BT-0000005 | VH-00514 | 2026-10-08 09:10:59 | 22.657 | 3.8101 | 86.33 | 1 | D10-R1 |

If `run_id` is left empty, or the run goes through `pl_writeback`, the run id is a generated or pipeline run id instead of `D10-R1`. The assertions in step 8 then need that prefix.

---

## STEP 4 · Bronze mutate — `nb_seed_bronze_fuel`, `batch = mutate`

Printed history: versions `0 CREATE TABLE · 1 WRITE · 2 WRITE · 3 UPDATE · 4 DELETE`. Exit JSON:

```json
{
  "batch": "mutate", "bronze_table": "lh_bronze.dbo.fuel_transaction", "version": 4, "rows": 50015,
  "changes": {"insert": 30, "update_preimage": 120, "update_postimage": 120, "delete": 15},
  "updated_keys_sample": ["BT-0000407", "BT-0000807", "BT-0001207"],
  "deleted_keys_sample": ["BT-0003013", "BT-0006013", "BT-0009013"],
  "change_table_rows_appended": 165
}
```

The key order inside `changes` can differ.

Spark cells:
- **4a** `DESCRIBE HISTORY` gives:

  | version | operation | key metric |
  |---|---|---|
  | 4 | DELETE | `numDeletedRows` = 15 |
  | 3 | UPDATE | `numUpdatedRows` = 120 |
  | 2 | WRITE | `numOutputRows` = 30 |
  | 1 | WRITE | 50000 |
  | 0 | CREATE TABLE | — |

  Metric names can vary slightly by runtime, for example with deletion vectors.
- **4b** `table_changes(…, 2, 4)` grouped:

  | _commit_version | _change_type | row_count |
  |---|---|---|
  | 2 | insert | 30 |
  | 3 | update_postimage | 120 |
  | 3 | update_preimage | 120 |
  | 4 | delete | 15 |

- **4c** BT-0000407 at version 3: `update_preimage 27.01` → `update_postimage 28.01` (+1.00)
- **4d** BT-0003013 at version 4: `delete`, amount `61.67` (the delete row carries the last image). The table now holds `row_count 50015 · sum_amount 4169578.55`.

SQL (STEP 4): the watermark is **still 1** and `target_rows` is still **50000**. Nothing moves until the next writeback run.

---

## STEP 5 · Injected failure — `run_id = D10-FAIL`, `inject_failure = True`

The notebook run **fails on purpose**. Before the error it prints:

```text
MERGE failed and was rolled back by the procedure: target rows AND watermark unchanged (still 1). The next run re-reads the same Bronze versions.
```

The error contains: `Injected failure after MERGE and watermark update, before COMMIT (test) - everything rolls back.` (SQL error 52099). There is no exit JSON.

SQL (STEP 5):

| run_log_id | run_id | status | from_version | to_version | rows_inserted | rows_updated | rows_deleted | message |
|---|---|---|---|---|---|---|---|---|
| n+1 | D10-FAIL | Failed | 1 | NULL | NULL | NULL | NULL | Error 52099: Injected failure after MERGE and watermark update, before COMMIT (test) - everything rolls back. |
| n | D10-R1 | Succeeded | -1 | 1 | 50000 | 0 | 0 | |

- `run_log_id` keeps counting across resets: `reset_writeback_demo.sql` uses DELETE on the run log, which does not reseed the IDENTITY.
- watermark → **1 / D10-R1** (unchanged)
- `rows_with_failed_run_id` → **0**

---

## STEP 6 · Run 2 — `run_id = D10-R2`, `inject_failure = False`

```json
{
  "run_id": "D10-R2", "entity": "fuel_transaction", "target_kind": "fabric_sqldb",
  "server": "<server>", "database": "<database>",
  "watermark_before": 1, "bronze_latest_version": 4,
  "status": "Succeeded", "rows_staged": 165, "rows_inserted": 30, "rows_updated": 120, "rows_deleted": 15,
  "rows_unchanged": 0, "watermark_after": 4,
  "bronze_version": 4, "bronze_active_rows": 50015, "bronze_sum_amount": "4169578.55",
  "bronze_hash_checksum": 107491270935465
}
```

`rows_staged` = 165: 30 inserts, 120 post-images and 15 deletes. Pre-images are dropped, so there is one row per key.

SQL (STEP 6):
- `wb.writeback_run WHERE run_id = 'D10-R2'` → `Succeeded | 1 → 4 | 165 | 30 | 120 | 15 | 0`
- BT-0000407 → `amount 28.01 | is_deleted 0 | _bronze_version 3 | _run_id D10-R2`
- soft-deleted TOP 5:

  | transaction_id | amount | is_deleted | deleted_at_utc | _bronze_version |
  |---|---|---|---|---|
  | BT-0003013 | 61.67 | 1 | <Bronze commit time of version 4> | 4 |
  | BT-0006013 | 22.15 | 1 | … | 4 |
  | BT-0009013 | 16.06 | 1 | … | 4 |
  | BT-0012013 | 124.75 | 1 | … | 4 |
  | BT-0015013 | 124.62 | 1 | … | 4 |

- `new_rows` (BT-0050001..BT-0050030) → **30**
- buckets:

  | bucket | row_count |
  |---|---|
  | unchanged | 49865 |
  | touched by run 2 | 150 |
  | soft-deleted | 15 |

  Total 50,030. 150 = 30 new + 120 updated.

---

## STEP 7 · Run 3 — `run_id = D10-R3` (nothing new in Bronze)

```json
{
  "run_id": "D10-R3", "entity": "fuel_transaction", "target_kind": "fabric_sqldb",
  "server": "<server>", "database": "<database>",
  "watermark_before": 4, "bronze_latest_version": 4,
  "status": "NoChange", "rows_staged": 0, "rows_inserted": 0, "rows_updated": 0, "rows_deleted": 0,
  "watermark_after": 4,
  "bronze_version": 4, "bronze_active_rows": 50015, "bronze_sum_amount": "4169578.55",
  "bronze_hash_checksum": 107491270935465
}
```

SQL (STEP 7):
- `D10-R3` → `NoChange | 4 → 4 | 0 | 0 | 0 | no new Bronze version (latest 4)`
- watermark → **4 / D10-R2**. A NoChange run never touches the watermark.

---

## STEP 8 · Parity and assertions

`wb.v_writeback_status`:

| last_bronze_version | last_status | active_rows | deleted_rows | sum_amount | hash_checksum | src_bronze_version | src_active_rows | src_sum_amount | src_hash_checksum | parity_ok |
|---|---|---|---|---|---|---|---|---|---|---|
| 4 | NoChange | 50015 | 15 | 4169578.55 | 107491270935465 | 4 | 50015 | 4169578.55 | 107491270935465 | 1 |

- keys → `keys_total 50030 · keys_distinct 50030 · active_rows 50015 · soft_deleted_rows 15`
- run log, in order:

  | run_id | status | from → to | inserted / updated / deleted |
  |---|---|---|---|
  | D10-R1 | Succeeded | -1 → 1 | 50000 / 0 / 0 |
  | D10-FAIL | Failed | 1 → NULL | NULL |
  | D10-R2 | Succeeded | 1 → 4 | 30 / 120 / 15 |
  | D10-R3 | NoChange | 4 → 4 | 0 / 0 / 0 |

Terminal: `python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10`

```text
CHECK 9 - DEV - target fabric_sqldb: <database> @ <server> - run prefix D10
  PASS  sql/w00_schema_ready (0s) objects present; watermark = 4; target rows = 50030
  PASS  sql/w01_run1_initial_load (0s) run 1: inserted=50000, updated=0, soft-deleted=0
  PASS  sql/w02_failed_run_rolled_back (0s) failed run rolled back: 0 rows with its run id; watermark stayed at 1; run 2 started from it
  PASS  sql/w03_run2_mutations (0s) run 2: inserted=30, updated=120, soft-deleted=15, unchanged=0
  PASS  sql/w04_run3_no_change (0s) run 3: NoChange, 0 changes, watermark still 4
  PASS  sql/w05_parity_with_bronze (0s) = Bronze v4: 50015 active rows, SUM(amount) 4169578.55, checksum 107491270935465
  PASS  sql/w06_exactly_once (0s) 50030 keys once each: 50015 active + 15 soft-deleted

==============================================================================================================================
STEP                            RESULT   SECS  DETAIL
------------------------------------------------------------------------------------------------------------------------------
sql/w00_schema_ready            PASS        0  objects present; watermark = 4; target rows = 50030
sql/w01_run1_initial_load       PASS        0  run 1: inserted=50000, updated=0, soft-deleted=0
sql/w02_failed_run_rolled_back  PASS        0  failed run rolled back: 0 rows with its run id; watermark stayed at 1; run 2 started from it
sql/w03_run2_mutations          PASS        0  run 2: inserted=30, updated=120, soft-deleted=15, unchanged=0
sql/w04_run3_no_change          PASS        0  run 3: NoChange, 0 changes, watermark still 4
sql/w05_parity_with_bronze      PASS        0  = Bronze v4: 50015 active rows, SUM(amount) 4169578.55, checksum 107491270935465
sql/w06_exactly_once            PASS        0  50030 keys once each: 50015 active + 15 soft-deleted
------------------------------------------------------------------------------------------------------------------------------
CHECK 9 PASSED  (PASS=7  SKIP=0  FAIL=0)
```

Exit code 0. The SECS values will be 0–2 s each.

---

## Fallback · one-click driver — `nb_d10_demo_driver` (INGESTION-ENGINE)

The driver runs R1 → mutate → FAIL → R2 → R3 through `notebookutils.notebook.run`. After each step it prints `===== <step> =====`, the exit JSON (as above) and a state line. For example, after R2:

```text
watermark=4  total=50030  active=50015  soft-deleted=15  rows with this run id=165  run log=Succeeded
```

After FAIL it prints `child notebook failed as expected: True; error contains: Injected failure` (or `52099`). It ends with:

```text
====================================================================================================
STEP                           RESULT  EXPECTED
----------------------------------------------------------------------------------------------------
R1 (a) initial load            PASS    {"status": "Succeeded", "rows_inserted": 50000, "rows_update
mutate Bronze CDF              PASS    {"version": 4, "rows": 50015, "changes": {"insert": 30, "upd
FAIL (d) rolled back           PASS    {"notebook_failed": true, "run_log_status": "Failed", "water
R2 (b) mutations               PASS    {"status": "Succeeded", "rows_inserted": 30, "rows_updated":
R3 (c) no change               PASS    {"status": "NoChange", "rows_inserted": 0, "rows_updated": 0
parity (e) target = Bronze     PASS    {"parity_ok": 1, "active_rows": 50015, "deleted_rows": 15}
----------------------------------------------------------------------------------------------------
CHECK 9 PASSED: 6/6 steps as expected
```

The run ids are the same as the live demo's (D10-R1, D10-FAIL, D10-R2, D10-R3), so the step 8 queries and the assertion runner work unchanged after the driver.

**Timing:** not measured on a tenant. Expect a few minutes for the first Spark session, then roughly 1–3 minutes per writeback run with 50,000 rows on a small capacity.
