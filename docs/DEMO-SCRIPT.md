# Wheels × Microsoft Fabric — Fuel build day: demo script D1 to D10

**Wednesday, December 2, 2026 · on site, Schaumburg IL · Central Time · primary environment DEV, fallback QA**

This is the script to run on the day. For every demo it gives the exact action, what you should see, and **why** the step is there (the point it proves for Wheels). Synthetic, fictitious data and illustrative names: this is not Wheels' model.

It reflects everything learned during the first tenant deployment on Tuesday evening (connection types, shortcut step, Arc sign-in, the measure rename to **Total Gallons**, the missing report). Deployment errors and their fixes are listed in `docs/DEPLOYMENT.md` §11.

---

## Conventions

| Shorthand | Meaning |
|---|---|
| **PS** | PowerShell 7 in the kit folder: `cd C:\Github\wheels-fuel-e2e-kit; .\.venv\Scripts\Activate.ps1`. The kit signs in with `az login`; nothing else to set. |
| **SQL (ctl)** | query editor of `sqldb_control` (DEV-Shared-REPORT-ENGINE) |
| **SQL (wh)** | query editor of `wh_gold` (DEV-Shared-REPORT-DATA-STANDARD) |
| **SQL (wb)** | query editor of `sqldb_writeback` (DEV-Shared-INGESTION-ENGINE) |
| **Mark Silver ready** | PS `python deploy\sql\run_sql.py --env DEV --target sqldb_control --file src\control-db\seed\demo_mark_silver_ready.sql` (the seed notebook also tries; the script is the sure way) |
| **Sync the SQL endpoint** | run `nb_refresh_sql_endpoint` (DEV-Shared-REPORT-ENGINE) with its default parameters — the same metadata refresh the orchestrator does first |
| Notebooks | `nb_seed_silver_fuel`, `nb_seed_bronze_fuel`, `nb_writeback_bronze_to_sql`, `nb_d10_demo_driver` are in DEV-Shared-INGESTION-ENGINE |
| Pipelines | `pl_gold_orchestrator` / `pl_gold_wave` / `pl_gold_entity` in DEV-Shared-REPORT-ENGINE |
| Model and reports | `sm_fuel`, `rpt_fuel_overview_backup` (and `rpt_fuel_overview` after D7) in DEV-Shared-REPORT-BI-STANDARD |

**Rule for the day:** if a demo overruns, cut the talking, never the "Expect" check.

---

## Day at a glance: what each demo needs and leaves

| Demo | Time | Needs before it starts | Leaves behind |
|---|---|---|---|
| D1 Environment & bootstrap | 10:35 | bootstrap done, `resolved.DEV.json` | nothing changed |
| D2 Control DB & dependencies | 10:45 | `sqldb_control` seeded | dependencies restored; two test runs in `ctl.run` |
| D3 CDC-aware dimensions | 11:10 | Silver batch 1, Gold empty, Silver ready | dims loaded; fact + snapshot on batch 1; Silver batch 2 loaded |
| D4 fact + DQ gate | 12:45 | D3 state | fact incremental with batch 2; bad rows quarantined |
| D5 Odometer changed-key set | 13:10 | D4 state | asset snapshot updated for 40 odometer-only vehicles |
| D6 Pipelines, failure blocking | 13:30 | pipelines + connections | green run, failed test run, green run; `sm_fuel` refreshed |
| D7 Views + Direct Lake + parity | 14:10 | Gold loaded, `sm_fuel` refreshed | report `rpt_fuel_overview` |
| D8 Security as data | 14:40 | test users, ClientScope members | entitlements back to the seed |
| D9 Git → DEV → QA | 15:10 | repo + workflow (or local fallback) | DEV and QA redeployed |
| D10 Writeback Bronze → SQL | 15:35 | `READY for D10` | writeback end state (R1, FAIL, R2, R3) |
| Monitoring | 15:55 | monitoring collecting since Tuesday evening | — |

---

## P. Preparation

### P1. Tuesday evening (DEV), in this order

1. **Update your local kit from the new zip without losing your values.** The zip carries placeholder config: keep yours.
   ```powershell
   $zip = "<path to wheels-fuel-e2e-kit.zip>"
   Expand-Archive $zip -DestinationPath $env:TEMP\kitnew -Force
   robocopy "$env:TEMP\kitnew\wheels-fuel-e2e-kit" C:\Github\wheels-fuel-e2e-kit /E /XF environments.yml resolved.*.json /XD .venv .git
   python deploy\cicd\generate_parameter_files.py
   ```
   *Why:* the new kit fixes sign-in, shortcuts, the writeback grant mode, a redeploy that would delete service-built reports, and the docs; `environments.yml` holds your real IDs and must not be overwritten.
2. **Refresh connection ID in config:** paste the connection created with **+ New** inside `refresh_sm_fuel` as `connections.powerbi` for DEV and QA, then `python deploy\cicd\generate_parameter_files.py`. *Why:* otherwise the next deploy puts the rejected connection back.
3. **Redeploy the pipelines once with the new kit** (keeps the UI fix, proves the config): `python deploy\cicd\deploy_items.py --env DEV --only report_engine`. Then open `pl_gold_orchestrator` → `refresh_sm_fuel` → Settings: the connection is your new one.
4. **Smoke tests while Gold has batch 1:** `python tests\run_smoke_tests.py --env DEV` → all PASS or SKIP; the first line shows `rls_bypass=1`.
5. **Backup report** (P5 below). *Why:* the kit ships the model only; D8 needs a report and D7 needs a fallback.
6. **Security for D8:** `sm_fuel` → Security → **ClientScope** → add `grp-fabric-dev-fuel-readers`; test users A and B in fuel-readers + sql-consumers, **not** engineers, MFA done, each in its own browser profile; SQL (wh) `SELECT * FROM sec.user_client;` shows A → CL-0001..0003, B → CL-0004..0006 in lower case. Sign in as A and B and open the backup report: 3 clients each.
7. **Workspace monitoring:** DEV-Shared-REPORT-ENGINE → Workspace settings → **Monitoring** → send to the Eventhouse in this Monitoring Item → **turn on data collection**; DEV-Shared-INGESTION-ENGINE → same, but send to the REPORT-ENGINE Monitoring Item. *Why:* collection starts only when turned on; one database then holds both the D6 and the D10 failures.
8. **Rehearse D3 to D6 exactly as scripted below** (about 45 minutes). *Why:* batch 2, the bad batch, the SQL endpoint sync and the failure injection have not run on this tenant yet.
9. **D10:** `python demos\D10\d10_prepare.py --env DEV --from seed --shell pwsh --yes` → `READY for D10`; rehearse once `python tests\writeback\run_writeback_check.py --env DEV --reset --run-prefix REH` → `CHECK 9 PASSED`; then `python demos\D10\d10_reset.py --env DEV --yes`.
10. **Reset DEV to the morning state (last):**
    ```powershell
    python deploy\sql\run_sql.py --env DEV --target wh_gold --file src\wh-gold\seed\reset_gold_demo.sql
    python deploy\sql\run_sql.py --env DEV --target sqldb_control --file src\control-db\seed\reset_runs_demo.sql
    ```
    Run `nb_seed_silver_fuel` with `batch="1"`, `reset=True`, then:
    ```powershell
    python deploy\bootstrap\bootstrap_fabric.py --env DEV --steps items,shortcuts,resolve
    python deploy\sql\run_sql.py --env DEV --target sqldb_control --file src\control-db\seed\demo_mark_silver_ready.sql
    python demos\D10\d10_preflight.py --env DEV
    ```
    Expect: Gold empty, run log empty, Silver batch 1 only, 6 shortcut lines `ok`, D10 preflight all GREEN.
11. **QA (only if time):** same connection fixes, Silver batch 1 + shortcuts + ready + orchestrator; `d10_prepare.py --env QA --shell pwsh --yes`; `run_writeback_check.py --env QA --reset --run-prefix D10` and leave it. Without QA, the fallback is your screenshots plus `demos/D10/expected_output.md`.

### P2. Wednesday 08:30

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | Capacity running (resume if paused); open every pinned tab | no sign-in prompts | a paused capacity looks like a broken demo |
| 2 | PS `python tests\run_smoke_tests.py --env DEV --only control_db` | PASS | proves sign-in, network and the control database in one call |
| 3 | PS `python demos\D10\d10_preflight.py --env DEV` | all GREEN | nothing ran overnight; D10 starts from run 0 |
| 4 | Attendees open the DEV workspaces, the repo and one SQL editor | everyone has access | access problems are fixed before Build 1, not during it |
| 5 | `docs/ANSWERS.md` on the second screen | ready | the 09:20 answers block points to the demos below |

### P3. 15:00, before BUILD 4

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | PS `python demos\D10\d10_preflight.py --env DEV` | `READY for D10` | any RED leaves 30 minutes to run `d10_reset.py --env DEV --yes` (5 to 10 min) |
| 2 | Open `nb_writeback_bronze_to_sql` and `nb_seed_bronze_fuel`, run their first cell | sessions started | Spark start-up happens before the audience is watching |
| 3 | Paste `demos/D10/d10_live_queries.sql` into SQL (wb) | queries ready | each `-- STEP n` block matches a step of D10 |
| 4 | Open the GitHub Actions page (or Azure DevOps Pipelines) | last run visible | D9 starts from a known green run |

### P5. Backup report (10 minutes, Tuesday evening while Gold is loaded)

1. DEV-Shared-REPORT-BI-STANDARD → `sm_fuel` → **Create a report** → **Start from scratch**.
2. Add five visuals:
   - Card: `Fuel Spend`
   - Card: `Transactions`
   - Line chart: `Fuel Spend` by `dim_date[date_value]`
   - Bar chart: `Out-of-Network Spend %` by `dim_client[client_name]`
   - Table: `fact_asset_snapshot` → `vehicle_bk`, `last_odometer`, `miles_since_last_fill`
3. Save as **`rpt_fuel_overview_backup`** (keep `rpt_fuel_overview` free for the live build).
4. Visuals show an error instead of numbers → `sm_fuel` settings → Gateway and cloud connections mapped to `DEV-sm_fuel`, and ReadAll on `wh_gold` for the REPORT-BI-STANDARD workspace identity.

After the Tuesday reset this report is blank until D6 reloads and refreshes; that is expected.

---

## D1 — Environment & bootstrap (10:35, 10 min)

**Proves:** the tiered workspaces are code and reproducible; `lh_silver_sc` sits next to `wh_gold`. Answers Q10 (Standard + Regulated) and Q3 (1,000-item limit).
**Start state:** bootstrap done for DEV; `config\resolved.DEV.json` present.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | Open `config\environments.yml`: workspace templates, role matrix, connections | IDs only, no secrets | workspaces, roles and identities are declared once and reviewed in Git |
| 2 | PS `python deploy\bootstrap\bootstrap_fabric.py --env DEV --dry-run` | every line "exists" or no change; one warning that `DEV-Shared-MIRRORED-DATA` is not managed by the kit | idempotent: running it again changes nothing. The warning is expected: that workspace belongs to the mirroring team |
| 3 | PS `python deploy\bootstrap\bootstrap_fabric.py --env DEV --count-items` | item counts far below 1,000 per workspace | tables, views, procs and table shortcuts do not count; reports and models do |
| 4 | Portal: DEV-Shared-REPORT-DATA-STANDARD → `wh_gold` and `lh_silver_sc`; open `lh_silver_sc` → Tables → `dbo` | 6 shortcut tables (client, driver, merchant, vehicle, fuel_transaction, odometer_reading) | three-part names (`lh_silver_sc.dbo.vehicle`) only work inside one workspace, so the shortcut lakehouse lives next to the warehouse |
| 5 | Open `config\resolved.DEV.json` | workspace and item IDs, SQL endpoints | every later script reads these; nothing is typed by hand |

**Say:** "Workspaces, identities, roles and items are code. The Regulated pair exists empty from day one."
**If it goes wrong:** `--offline` shows the plan without API calls; otherwise show screenshots.

---

## D2 — Control DB & dependencies (10:45, 25 min)

**Proves:** the control framework lives in a database and dependencies are rows (check 2). Answers Q1.
**Start state:** `sqldb_control` published and seeded.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | SQL (ctl) `SELECT * FROM ctl.entity;` then `SELECT * FROM ctl.entity_dependency;` | 6 entities; dependency rows | the graph is data, not pipeline code |
| 2 | SQL (ctl) `SELECT entity_name, wave FROM ctl.v_entity_wave ORDER BY wave, entity_name;` | wave 1: 3 dims · 2: dim_vehicle · 3: fact_fuel_txn · 4: fact_asset_snapshot | waves are computed from the rows: dims in parallel, the fact when they finish |
| 3 | SQL (ctl) `DELETE FROM ctl.entity_dependency WHERE entity_id = (SELECT entity_id FROM ctl.entity WHERE entity_name = 'masterdata.dim_vehicle');` then re-run step 2 | dim_vehicle moves to wave 1 | change a row, the schedule changes: no redeploy |
| 4 | Restore: PS `python deploy\sql\run_sql.py --env DEV --target sqldb_control --file src\control-db\seed\control_seed_fuel.sql`, re-run step 2 | back to waves 1 to 4 | the seed is idempotent (MERGE), so it is also the repair script |
| 5 | Run `tests\sql\control_db\tc03_cycle_detection.sql` in SQL (ctl) | PASS: cycle detected, run refused, rolled back | a bad dependency row cannot hang the platform |
| 6 | Run `tests\sql\control_db\tc02_failure_blocks_downstream.sql`; then `SELECT * FROM ctl.run_step WHERE run_id = '<printed run>';` | PASS; downstream steps `Blocked` with `blocked_by_entity_id` | failure semantics live in the database, so the pipeline never needs to know the graph (check 3, control plane) |
| 7 | Show `ctl.silver_readiness`, `ctl.usp_step_can_run`, `ctl.ingest_mapping` and `nb_migrate_control_tables` | readiness rows for 6 Silver tables | Gold runs only on Silver that is ready; the migration notebook copies today's lakehouse control rows |

**Say:** "The Bronze→Silver framework keeps its 30 tables with no dependencies: that is just 'everything in wave 1'. Silver→Gold adds dependency rows."
**If it goes wrong:** PS `python tests\run_smoke_tests.py --env DEV --only control_db`. tc02 runs in `test` mode, so it never blocks the real runs of D6.

---

## D3 — CDC-aware dimensions (11:10, 35 min)

**Proves:** SCD1/SCD2 dims from CDC Silver (pre/post images, soft deletes), atomic and idempotent (check 4). Answers Q6.
**Start state:** Silver batch 1, Gold empty, Silver ready.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | SQL (wh) `SELECT TOP 20 * FROM lh_silver_sc.dbo.vehicle ORDER BY _commit_version DESC;` | change rows with `_change_type`, `_commit_version`, `_is_deleted` | Trility's Silver keeps every change; Gold must pick the latest post-image per key |
| 2 | Walk through `masterdata.usp_load_dim_vehicle` | window → latest post-image → expire → insert → watermark → truncate stg → log, one transaction | one entity is one atomic unit; not one giant transaction for the run |
| 3 | SQL (wh) `EXEC masterdata.usp_load_dim_client 'MANUAL-1'; EXEC masterdata.usp_load_dim_driver 'MANUAL-1'; EXEC masterdata.usp_load_dim_merchant 'MANUAL-1'; EXEC masterdata.usp_load_dim_vehicle 'MANUAL-1';` | about 25 clients, 1,500 drivers, 300 merchants, 2,000 vehicles (+ the -1 member) | dims first, so facts never wait on a missing key |
| 4 | SQL (wh) `SELECT * FROM etl.v_watermark_current;` and `SELECT TOP 20 * FROM etl.load_log ORDER BY logged_at DESC;` | one watermark per entity and source; log rows with `MANUAL-1` | watermarks are append-only rows: parallel dims never update the same row (Fabric Warehouse detects write-write conflicts per table) |
| 5 | Re-run the four procs with `'MANUAL-2'` | `rows_affected` 0; no new watermark rows | re-runs are no-ops (check 4: zero duplicates) |
| 6 | **New — prepare D4/D5 (1 min, quietly):** SQL (wh) `EXEC fuel.usp_load_fact_fuel_txn 'MANUAL-2B'; EXEC fuel.usp_load_fact_asset_snapshot 'MANUAL-2B';` | about 50,000 fact rows; one snapshot row per vehicle | builds the batch 1 baseline, so D4 shows a true **incremental** load and D5 has a real **before** value |
| 7 | Run `nb_seed_silver_fuel` with `batch="2"` (2 to 3 min; start it during step 2 if time is tight) → **Mark Silver ready** → **Sync the SQL endpoint** | notebook prints batch 2 counts; refresh notebook succeeds | the SQL endpoint syncs Delta metadata asynchronously; without the sync, a proc could read the previous version |
| 8 | SQL (wh) `EXEC masterdata.usp_load_dim_vehicle 'MANUAL-3';` then `SELECT vehicle_bk, vehicle_sk, status, fuel_type, effective_from, effective_to, is_current FROM masterdata.dim_vehicle WHERE vehicle_bk IN (SELECT vehicle_bk FROM masterdata.dim_vehicle GROUP BY vehicle_bk HAVING COUNT(*) > 1) ORDER BY vehicle_bk, effective_from;` | 25 vehicles with 2 versions, contiguous dates, one `is_current` each | SCD2 history from pre/post images |
| 9 | SQL (wh) `SELECT * FROM masterdata.dim_vehicle WHERE vehicle_sk = -1;` | the Unknown member | facts that arrive before their vehicle get -1, never a lost row |
| 10 | Optional: `EXEC masterdata.usp_rebuild_dim_merchant_ctas 'REBUILD-1';` | CTAS + validate + rename swap; keys preserved | the IDENTITY gotcha on CTAS rebuilds, solved in the proc |

**Say:** "Stage, merge, advance its own watermark, clean staging, commit. Re-runs are no-ops."
**If it goes wrong:** batch 2 slow → switch to QA (batch 2 pre-loaded). A proc error rolls back everything: read the THROW text and re-run.

---

## D4 — fact_fuel_txn + DQ gate (12:45, 25 min)

**Proves:** incremental fact with a DQ gate, soft deletes and late-arriving members; watermarks advance only on success (check 4). Answers Q2 and Q6.
**Start state:** D3 done (dims, batch 1 baseline, batch 2 in Silver and synced).

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | SQL (wh) `EXEC fuel.usp_load_fact_fuel_txn 'MANUAL-4';` | only the batch 2 window is read; table total about 51,500 rows | incremental by watermark: the 50,000 baseline rows are not touched again |
| 2 | SQL (wh) `SELECT fuel_txn_bk, is_deleted, updated_run_id FROM fuel.fact_fuel_txn WHERE fuel_txn_bk IN ('FT-0000101','FT-0000202','FT-0000303');` | `is_deleted = 1`, rows still there, `updated_run_id = MANUAL-4` | deletes are soft: reports exclude them, audit keeps them |
| 3 | SQL (wh) `SELECT fuel_txn_bk, vehicle_bk, vehicle_sk, client_bk FROM fuel.fact_fuel_txn WHERE vehicle_bk = 'VH-90001';` | `vehicle_sk = -1`, `client_bk` NULL | late-arriving vehicle: the row is kept, and RLS hides it from every business user until it is re-keyed |
| 4 | Optional: `nb_seed_silver_fuel` `batch="late"` → Mark Silver ready → Sync → `EXEC masterdata.usp_load_dim_vehicle 'MANUAL-4L'; EXEC fuel.usp_load_fact_fuel_txn 'MANUAL-4L';` → re-run step 3 | `VH-90001` now has a real `vehicle_sk` | the fact re-keys -1 automatically when the member arrives |
| 5 | `nb_seed_silver_fuel` `batch="bad"` → Mark Silver ready → **Sync the SQL endpoint** → SQL (wh) `EXEC fuel.usp_load_fact_fuel_txn 'MANUAL-5';` | proc succeeds | bad rows do not stop the business |
| 6 | SQL (wh) `SELECT reason, COUNT(*) FROM dq.quarantine_fuel_txn GROUP BY reason;` and `SELECT * FROM dq.check_result WHERE run_id = 'MANUAL-5';` | NULL_BUSINESS_KEY 2 · DUPLICATE_KEY_IN_BATCH 2 · NEGATIVE_GALLONS 3 · UNKNOWN_MERCHANT 3; 30 good rows loaded | quarantine with a reason and a run id; check results are data |
| 7 | Run `tests\sql\wh_gold\t07_watermark_only_on_success.sql` in SQL (wh) | PASS | a failed load leaves the watermark where it was (check 4) |
| 8 | Show `client_daily_avg_ppg` and `price_per_gallon_variance_vs_client_avg` | computed columns in the fact | business logic is computed once in Gold and reused by views and the model |

**Say:** "If more than half the window is bad, the load aborts and everything downstream is blocked."
**If it goes wrong:** `bad` already loaded → show the existing quarantine rows. t07 fails because a hook row was left → `DELETE FROM etl.test_hook;` and re-run.

---

## D5 — Odometer: the changed-key set (13:10, 20 min)

**Proves:** a change in a joined table (odometer) updates the asset fact although the vehicle row did not change (check 5). Answers Q5.
**Start state:** snapshot built on batch 1 (D3 step 6); batch 2 in Silver and synced.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | SQL (wh) `SELECT * FROM etl.v_watermark_current WHERE entity_name = 'fuel.fact_asset_snapshot';` | three watermarks: vehicle, odometer_reading, fuel_transaction | each source moves on its own clock |
| 2 | Open `fuel.usp_load_fact_asset_snapshot` | UNION of changed keys from the 3 sources → recompute those rows → MERGE → 3 watermarks in one transaction | small, exact, re-runnable |
| 3 | SQL (wh) `SELECT TOP 1 vehicle_bk FROM lh_silver_sc.dbo.odometer_reading WHERE source = 'telematics';` then `SELECT vehicle_bk, last_odometer, last_odometer_ts, last_odometer_source, updated_run_id FROM fuel.fact_asset_snapshot WHERE vehicle_bk = '<that vehicle>';` | **before:** older odometer, `updated_run_id = MANUAL-2B` | the baseline from D3 step 6 |
| 4 | SQL (wh) `EXEC fuel.usp_load_fact_asset_snapshot 'MANUAL-6';` | result shows `changed_keys` | only the changed keys are recomputed |
| 5 | Re-run the snapshot query of step 3; then `SELECT COUNT(*) FROM masterdata.dim_vehicle WHERE vehicle_bk = '<that vehicle>';` | **after:** new `last_odometer`, source `telematics`, `updated_run_id = MANUAL-6`; 1 vehicle version | the driving table did not change, the fact did |
| 6 | Run `tests\sql\wh_gold\t03_odometer_only_change.sql` | PASS for all 40 vehicles | proven for every odometer-only vehicle, not just one |

**Say:** "The driving table doesn't have to change. We union the keys that changed anywhere and move all three watermarks together."
**If it goes wrong:** snapshot already rebuilt by a pipeline run → show `updated_run_id` and the watermark rows instead of before/after.

---

## D6 — Parent / wave / child pipelines, failure blocking, metadata refresh (13:30, 30 min)

**Proves:** one parent pipeline runs the Fuel domain from metadata (check 1); a failure blocks downstream (check 3); SQL endpoint metadata is refreshed first. Answers Q4 and Q1.
**Start state:** pipelines deployed, connections set (OAuth for `sqldb_control`/`wh_gold`, refresh connection made with **+ New**), Gold in D5 state.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | Open `pl_gold_orchestrator` | `lkp_run_start` → `nb_refresh_sql_endpoint` → `lkp_max_wave` → ForEach wave → `pl_gold_wave` → `pl_gold_entity` → `lkp_run_end` → fail or `refresh_sm_fuel` | the pipeline asks the database which wave is next and whether an entity may run |
| 2 | Explain the child pipeline | — | a ForEach cannot contain a ForEach; one entity failing must not crash its siblings |
| 3 | Open `nb_refresh_sql_endpoint` | `POST .../sqlEndpoints/{id}/refreshMetadata` for exactly the Silver tables of the run, polled to completion | metadata sync is asynchronous, so it is made explicit (refines the earlier "no refresh needed" answer) |
| 4 | Run the orchestrator (`cadence_group` daily, `run_mode` normal) → SQL (ctl) `SELECT TOP 5 * FROM ctl.v_run_summary ORDER BY started_at DESC;` | all green incl. `refresh_sm_fuel`; status `Succeeded` (few minutes) | check 1. Procs are idempotent, so running after the manual D3 to D5 loads only processes what is new |
| 5 | SQL (ctl): run `src\control-db\seed\demo_fault_injection.sql` (`@enable = 1`) → run the orchestrator with `run_mode` **test** | run ends Failed at `fail_gold_run` with `GOLD_RUN_FAILED`; independent branches finish first | the run completes everything it safely can before failing |
| 6 | SQL (ctl): run `monitoring\sql\blocked_chains.sql` | dim_vehicle Failed → fact_fuel_txn, fact_asset_snapshot Blocked; dim_client/driver/merchant Succeeded | check 3: 1 Failed, 2 Blocked, 3 Succeeded |
| 7 | Same script with `DECLARE @enable bit = 0;` → run the orchestrator normally | green | recovery is just a normal run |

**Say:** "The pipeline doesn't know the graph. The warehouse proc activity retries once after 30 s, which is safe because every proc is an idempotent atomic unit."
**If it goes wrong:** `lkp_run_start` stays Queued → the `sqldb_control` connection must be OAuth 2.0. A run stuck Running → SQL (ctl) `EXEC ctl.usp_run_end @run_id = '<id>', @status = 'Failed';`. `refresh_sm_fuel` rejects the connection kind → recreate it with **+ New** in the activity. Pipelines unavailable → run the procs in wave order from SQL and show tc02.

---

## D7 — rpt views + Direct Lake model + parity (14:10, 30 min)

**Proves:** one consumer contract for SQL tools and one Direct Lake model, with the same numbers (check 6). Answers Q2.
**Start state:** Gold loaded and `sm_fuel` refreshed by D6; `rpt_fuel_overview_backup` exists.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | SQL (wh) `SELECT TOP 20 * FROM rpt_fuel.v_fuel_transactions;` · `SELECT TOP 20 * FROM rpt_fuel.v_fuel_spend_daily ORDER BY txn_date DESC;` · `SELECT TOP 20 * FROM rpt_fuel.v_asset_status;` | rows | views are a thin contract for SQL tools |
| 2 | Open `sm_fuel` (web modeling or TMDL view) | expression `AzureStorage.DataLake(onelake…/wh_gold)`; tables (not views); relationships; 6 measures incl. **Total Gallons** | Direct Lake on OneLake reads tables, never views, and never falls back to DirectQuery |
| 3 | Build the report live: card `Fuel Spend`, card `Transactions`, line `Fuel Spend` by `dim_date[date_value]`, bar `Out-of-Network Spend %` by `dim_client[client_name]`, table `fact_asset_snapshot` (`vehicle_bk`, `last_odometer`, `miles_since_last_fill`). Save as **`rpt_fuel_overview`** | report with numbers in seconds | thin measures over Gold: no logic re-implemented in the report |
| 4 | SQL (wh): run `tests\sql\wh_gold\t09_parity_view_vs_fact.sql`; then `tests\dax\parity.dax` in DAX query view (model in the web, or Power BI Desktop connected live) | same `Fuel Spend` overall and for CL-0001 last 30 days | check 6: one number, two tools |

**Say:** "Business logic lives once, in Gold tables. The views are for SQL tools; the model is thin measures over the same tables."
**If it goes wrong:** live build slow → open `rpt_fuel_overview_backup`. Visuals error → model settings → Gateway and cloud connections → `DEV-sm_fuel`; ReadAll on `wh_gold` for the BI workspace identity. Direct Lake on OneLake blocked in the tenant → `src/fabric/alternatives/sm_fuel.directlake-on-sql.expressions.tmdl`. Use **Total Gallons** (there is no `Gallons` measure; `gallons` is the column).

---

## D8 — Security once, as data (14:40, 30 min)

**Proves:** one entitlement table drives warehouse RLS (SQL) and model RLS (Power BI); two users see only their clients in both (check 7). Answers Q8 (partly).
**Start state:** test users ready (P1 step 6); ClientScope has fuel-readers; `wh_gold` shared Read-only with sql-consumers.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | SQL (wh) `SELECT * FROM sec.user_client;` | 6 rows: A → CL-0001..0003, B → CL-0004..0006 | entitlements are rows |
| 2 | Show `src/wh-gold/Scripts/post/03_rls.sql`: `sec.fn_client_filter` + `sec.client_scope_policy` | filter on `USER_NAME()`, `rls_bypass` exempt, policy on 4 tables | warehouse RLS for SQL users |
| 3 | Show `roles/ClientScope.tmdl` | same table, `USERPRINCIPALNAME()` | model RLS from the same table |
| 4 | Test user A (private window): SQL editor → `tests\security\rls_check.sql`; open `rpt_fuel_overview` | SQL and report: CL-0001..0003 only | same answer in both tools |
| 5 | Test user B: same | CL-0004..0006 | |
| 6 | `sm_fuel` → Security → **Test as role** ClientScope + other user = A | same totals as A's SQL | proves the model rule without switching browsers |
| 7 | SQL (wh) `INSERT INTO sec.user_client VALUES (LOWER('<upnA>'), 'CL-0007', 'demo', SYSUTCDATETIME());` | A sees CL-0007 in SQL at once; in Power BI after the next refresh/reframe | security is data: grant by inserting a row |
| 8 | Clean up: `DELETE FROM sec.user_client WHERE client_bk = 'CL-0007' AND granted_by = 'demo';` | back to 6 rows | leaves the seed state for D9's smoke tests |

**Say:** "One table, two enforcement points. Power BI users never touch the warehouse; the model reads with its own identity and applies the same entitlements."
**If it goes wrong:** a test user sees everything → they are Contributor+ on the BI workspace or in the engineers group. Sees nothing → compare `SELECT USER_NAME()` with the stored lower-case UPN. ClientScope empty after a redeploy → re-add fuel-readers.

---

## D9 — Git → dacpac + fabric-cicd DEV → QA + smoke tests (15:10, 25 min)

**Proves:** the same commit deploys DEV then QA; SQL via DACPAC, items via fabric-cicd; smoke tests gate the promotion (check 8). Answers Q7 and Q11.
**Start state:** GitHub environments DEV/QA (QA with a required reviewer), OIDC federated credential, runner online — **and QA connection IDs filled in config** (otherwise the QA job stops on unresolved placeholders).

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | Show the repo: `src/wh-gold`, `src/control-db`, `src/writeback-db` (SQL projects), `src/fabric/<workspace>` (items + generated `parameter.yml`), `deploy/*` | — | one repository, code only |
| 2 | Make a visible change (a measure description in TMDL, or a column alias in `rpt_fuel.v_fuel_spend_daily`) → commit → push to `main` | workflow starts | Git is the source of truth for every environment |
| 3 | Watch `fabric-deploy`: build (lint + dacpacs) → DEV (resolve, SqlPackage, fabric-cicd, smoke tests) → **approve** → QA | DEV green, approval, QA green | the gate is a human approval plus smoke tests |
| 4 | Open QA: the change is there; QA pipelines point to QA `wh_gold`; PS `python tests\run_smoke_tests.py --env QA` | PASS (SKIP allowed for data tests in an empty QA) | `parameter.yml` replaced the placeholders per environment |
| 5 | Show `deploy\cicd\check_placeholders.py` and `docs/DEPLOYMENT.md` (§2, §3, §11) | no real IDs in Git | connections are created once per environment and injected; private links → runner in the VNet |
| 6 | Check `sm_fuel` → Security → ClientScope after the DEV deploy | fuel-readers still listed (re-add if not) | role members live in the service, not in Git |

**Say:** "Git holds code, not data or connections. Warehouse and SQL database items are shells for fabric-cicd; their schema ships as DACPACs." The service-built reports survive the redeploy: the kit only owns `sm_fuel` in the BI workspace.
**If it goes wrong (local fallback, your account):**
```powershell
.\deploy\sql\deploy_sql.ps1 -Env QA
python deploy\cicd\deploy_items.py --env QA
python tests\run_smoke_tests.py --env QA
```
QA not configured → show the same sequence against DEV with `deploy_items.py --env DEV --only report_bi_standard` and narrate the QA step.

---

## D10 — Writeback Bronze → SQL (15:35, 20 min)

**Proves:** a Bronze change lands in a SQL Server-type database exactly once (check 9). Default target: SQL database in Fabric `sqldb_writeback`; same code and dacpac for Azure SQL Hyperscale; `pl_writeback_copy` for on-premises SQL Server.
**Start state:** `READY for D10` (P3), Spark sessions warm, `d10_live_queries.sql` pasted. Type the run ids exactly: the assertions find the runs by prefix.

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | Spark cells 1a to 1c of `d10_bronze_checks.sql`: `DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction` and `SHOW TBLPROPERTIES lh_bronze.dbo.fuel_transaction` | version 1 = 50,000 rows; `delta.enableChangeDataFeed = true` | the change feed is the source of truth for what changed |
| 2 | SQL (wb) `-- STEP 2`: `SELECT * FROM wb.writeback_entity;` · `SELECT * FROM wb.writeback_watermark;` · `SELECT COUNT(*) FROM wb.fuel_transaction;` | metadata row; watermark **-1**; 0 rows | the target owns its watermark |
| 3 | Run `nb_writeback_bronze_to_sql` with `run_id = D10-R1`; SQL (wb) `-- STEP 3`: `SELECT * FROM wb.v_writeback_status;` | exit JSON `rows_inserted = 50000`; watermark 1; `parity_ok = 1` | initial load through the same MERGE path as every later run |
| 4 | Run `nb_seed_bronze_fuel` with `batch = mutate`; Spark cells 4a to 4d; SQL (wb) `-- STEP 4` | change feed: insert 30, update pre/post 120, delete 15 (versions 2 to 4); target unchanged | nothing moves until the writeback runs |
| 5 | Run the writeback with `inject_failure = True`, `run_id = D10-FAIL`; SQL (wb) `-- STEP 5` | notebook fails ("Injected failure after MERGE and watermark update, before COMMIT"); run `Failed`; watermark **still 1**; 0 rows with `_run_id = 'D10-FAIL'` | watermark and data move in one transaction: a failure rolls both back |
| 6 | Run with `run_id = D10-R2`, `inject_failure = False`; SQL (wb) `-- STEP 6` | **30 inserted, 120 updated, 15 soft-deleted**; BT-0000407 amount +1.00; deleted rows with `deleted_at_utc` | the next run catches up from the same Bronze versions |
| 7 | Run with `run_id = D10-R3`; SQL (wb) `-- STEP 7` | `NoChange`, 0 changes, watermark unchanged | re-applying is a no-op (row hash compare) |
| 8 | PS `python tests\writeback\run_writeback_check.py --env DEV --assert-only --run-prefix D10`; SQL (wb) `-- STEP 8` | W00 to W06 PASS; 50,015 active rows; `parity_ok = 1`; run log R1 → FAIL → R2 → R3 | check 9: exactly once, proven by assertions |
| 9 | Talk: Hyperscale (`target_kind: azure_sql`, same dacpac with `AllowIncompatiblePlatform`, Entra-only) and on-premises via `pl_writeback_copy` | — | same code, the target is a config value |

**Say:** "The watermark lives in the target database and moves in the same transaction as the MERGE: it can never run ahead of the data."
**If it goes wrong:** steps going wrong → run `nb_d10_demo_driver` (one click: R1 → mutate → FAIL → R2 → R3 with the same run ids; `reset_first = True` if DEV left the start state), then step 8. `getToken` audience refused → `auth = service_principal` or QA. `mutate` refuses ("already applied") → show `wb.v_writeback_status` and assert with the prefix used earlier. Anything else → QA end state: `-- STEP 8` in QA + `run_writeback_check.py --env QA --assert-only --run-prefix D10`. No tenant: narrate `demos/D10/expected_output.md`.

---

## Monitoring (15:55, 10 min)

| # | Do | Expect | Why |
|---|---|---|---|
| 1 | Monitoring KQL database (REPORT-ENGINE): `monitoring\kql\failed_jobs_24h.kql` with `let window = 8h;` | the D6 test run and the D10 injected failure (not Tuesday's rehearsal) | platform-level evidence, independent of the control tables |
| 2 | `monitoring\kql\duration_trend.kql` | run durations over time | spot slow drift before an SLA miss |
| 3 | SQL (ctl) `monitoring\sql\run_log.sql`, `freshness_vs_sla.sql` | today's runs; freshness per entity | the control database is the business view of the runs |
| 4 | SQL (wb) `monitoring\sql\writeback_status.sql` | last runs, watermark, parity | the writeback has its own log |

Quick check before the room: `ItemJobEventLogs | top 20 by Timestamp desc`.

**Say:** "Every run leaves a row: Gold runs in `ctl.run`/`ctl.run_step`, writeback runs in `wb.writeback_run`, and Fabric jobs in the monitoring database. All queryable, all alertable."

---

## After the session

1. PS `python demos\D10\d10_reset.py --env DEV --yes`.
2. Pause the Fabric capacities; delete the Hyperscale resource group if you created one.
3. Scorecard (16:05): green / amber / red per check 1 to 9 with the screen that proves it.

## Expected numbers (cheat sheet)

| Where | Number |
|---|---|
| Silver batch 1 | 25 clients · ~1,500 drivers · ~300 merchants · ~2,000 vehicles · ~50,000 transactions |
| D3 SCD2 after batch 2 | 25 vehicles with 2 versions |
| D4 fact after batch 2 | ~51,500 rows; FT-0000101/202/303 soft-deleted; VH-90001 at -1 |
| D4 quarantine | 2 NULL_BUSINESS_KEY · 2 DUPLICATE_KEY_IN_BATCH · 3 NEGATIVE_GALLONS · 3 UNKNOWN_MERCHANT; 30 good rows |
| D5 | 40 odometer-only vehicles updated; t03 PASS |
| D6 injected run | 1 Failed · 2 Blocked · 3 Succeeded; `GOLD_RUN_FAILED` |
| D8 | A: CL-0001..0003 · B: CL-0004..0006 |
| D10 | R1 50,000 / 0 / 0 · FAIL: watermark stays 1 · R2 30 / 120 / 15 · R3 0 · 50,015 active rows, `parity_ok = 1` |
