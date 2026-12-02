# Wheels × Microsoft Fabric — Fuel domain build day: demo runbook

> **Demo day:** run the demos from [`docs/DEMO-SCRIPT.md`](DEMO-SCRIPT.md) (step-by-step, expected results and the reason for each step). Deployment errors and fixes: `docs/DEPLOYMENT.md` §11.

**Wednesday, December 2, 2026 · on site, Schaumburg IL · all times Central Time (CST, UTC-6)**
**Goal of the day: “Fuel domain, end to end, working by 16:00”**: Silver → Gold warehouse → Direct Lake semantic model → report, orchestrated from metadata, secured, and deployed DEV → QA from Git.
**Plus (BUILD 4, D10):** writeback from the Fabric **Bronze** layer to a SQL Server-type database — check 9 “a Bronze change lands in the SQL database exactly once” (`docs/WRITEBACK.md`).

> Illustrative names and synthetic, fictitious data. This is not Wheels’ actual model. Validate everything in DEV before using it anywhere else.
> Partner context: the Bronze/Silver layer and its metadata framework were built by Trility (Scott Lake, Colin Gardner). Today builds Silver → Gold on top of it.

---

## 1. Agenda

| Time (CT) | Block | Content | Demos |
|---|---|---|---|
| 08:30 | Arrival / access check | Badges, Wi-Fi, capacity up, sign-ins (presenter, 2 test users), workspaces visible, VNet runner online | — |
| 09:00 | Welcome, goal, what changed | Goal of the day, the tiered workspace design (“v2d”), what changed since November (SQL endpoint metadata refresh guidance, write-write conflicts → append-only watermarks) | — |
| 09:20 | The 11 answers, with live proofs | `docs/ANSWERS.md`, one slide or one screen per answer, each pointing to the demo that proves it; answer 12 (writeback) is announced here and proven in D10 | short previews |
| 10:20 | Break | | |
| 10:35 | **BUILD 1 — control framework + MasterData dims** | D1 env & bootstrap (10 min) · D2 control DB & dependencies (25 min) · D3 CDC-aware dims (35 min) | D1, D2, D3 |
| 12:00 | Lunch | | |
| 12:45 | **BUILD 2 — Fuel facts + orchestration** | D4 fact_fuel_txn + DQ gate (25 min) · D5 odometer changed-key set (20 min) · D6 parent/wave/child pipelines + failure blocking + metadata refresh (30 min) | D4, D5, D6 |
| 14:00 | Break | | |
| 14:10 | **BUILD 3 — consume & secure** | D7 rpt views + Direct Lake model + parity (30 min) · D8 security once as data: entitlement table → warehouse RLS + model RLS, test 2 users (30 min) | D7, D8 |
| 15:10 | **BUILD 4 — ship & run** (15:10–16:05) | D9 Git → dacpac + fabric-cicd DEV → QA + smoke tests (25 min) · D10 writeback Bronze → SQL (20 min) · monitoring (10 min) | D9, D10 |
| 16:05 | Wrap-up (16:05–16:30) | Scorecard against the 9 checks, owners and next steps | — |

Buffer: BUILD 1 ends at 11:45 (15 min buffer before lunch). If a demo overruns, cut the “what to say” extras first, never the expected-result check.

---

## 2. The 9 checks (scorecard for 16:05)

| # | Criterion | Proven by | Evidence to show |
|---|---|---|---|
| 1 | One parent pipeline runs Fuel Silver → Gold → model green | D6 | `pl_gold_orchestrator` run all green incl. `refresh_sm_fuel`; `ctl.v_run_summary` status `Succeeded` |
| 2 | Dependencies are rows, not code | D2 | `ctl.entity_dependency` rows → `ctl.v_entity_wave` waves 1-4; change a row, waves change |
| 3 | Injected failure blocks downstream | D6 (+ tc02) | `dim_vehicle` Failed → `fact_fuel_txn`, `fact_asset_snapshot` Blocked; dims in wave 1 Succeeded |
| 4 | Re-run adds zero duplicates; watermarks advance only on success | D3/D4 (+ t01, t07, `--rerun`) | second run: 0 rows; hooked failure leaves `etl.watermark` unchanged |
| 5 | Odometer-only change updates the asset fact | D5 (+ t03) | 40 vehicles updated through `odometer_reading` only |
| 6 | Same fuel spend in SQL view and Power BI | D7 (+ t09, parity.dax) | identical totals, overall and for CL-0001 last 30 days |
| 7 | Two test users see only their clients in both tools | D8 | user A: CL-0001..0003, user B: CL-0004..0006 in SQL and in the report |
| 8 | Same code deployed DEV → QA from Git | D9 | one commit → GitHub Actions/Azure DevOps run → DEV → approval → QA, smoke tests green |
| 9 | A Bronze change lands in the SQL database exactly once | D10 (+ `tests/writeback`) | run 1 = 50,000 inserted; run 2 = 30 inserted / 120 updated / 15 soft-deleted; run 3 = 0 changes; injected failure → watermark unchanged, next run catches up; `wb.v_writeback_status.parity_ok = 1` (50,015 active rows, `SUM(amount)` and row-hash checksum = Bronze) |

---

## 3. T-minus checklist — Tuesday, December 1 (evening, Chicago)

**Environment (demo tenant, DEV and QA)**
- [ ] Capacity (F SKU) running and not paused; note the capacity IDs in `config/environments.yml`.
- [ ] Tenant settings on: service principals can use Fabric APIs; workspace identity; Git integration; users can create Fabric items; (if used) workspace private links for DATA/ENGINE workspaces.
- [ ] Entra groups exist and object IDs are in the config: `grp-fabric-{dev,qa}-engineers`, `-fuel-readers`, `-sql-consumers`. Deployment SP app/object ID + display name filled in.
- [ ] Two **test users** (A, B): MFA set up, browser profiles ready, **not** in the engineers group, members of fuel-readers and sql-consumers.
- [ ] `python deploy/bootstrap/bootstrap_fabric.py --env DEV` and `--env QA` ran clean; `config/resolved.DEV.json` / `resolved.QA.json` exist.
- [ ] Connections created per env (sqldb_control, wh_gold, Power BI, sm_fuel fixed identity) and IDs pasted; `python deploy/cicd/generate_parameter_files.py` re-run and committed.
- [ ] Manual grants done: wh_gold shared **Read only** to sql-consumers; **ReadAll** on wh_gold for the sm_fuel fixed identity; **ReadAll** on lh_silver for the REPORT-ENGINE workspace identity.
- [ ] `deploy/sql/deploy_sql.sh DEV --seed-security` and `deploy/cicd/deploy_items.py --env DEV --include-demo` succeeded.

**Data state for the morning (DEV) — “clean slate + batch 1 loaded into Silver only”**
- [ ] `nb_seed_silver_fuel` batch=1 (reset=True if re-preparing) → ~50,000 transactions in `lh_silver`.
- [ ] Bootstrap shortcuts step done after the seed (`--steps items,shortcuts,resolve`); `lh_silver_sc` shows 6 tables.
- [ ] Silver readiness set (notebook template cell, or `src/control-db/seed/demo_mark_silver_ready.sql`).
- [ ] Gold is **empty** (fresh `wh_gold` publish) so D3/D4 start from zero. Keep a **pre-loaded backup** of the same state in QA (see recovery plans).
- [ ] Dry run once end-to-end the evening before: orchestrator run → `tests/run_smoke_tests.py --env DEV` → all PASS/SKIP.
- [ ] Then reset DEV to the morning state: `src/wh-gold/seed/reset_gold_demo.sql` (wh_gold) + `src/control-db/seed/reset_runs_demo.sql` (sqldb_control), re-seed Silver with batch=1 and reset=True, re-run the shortcuts step and readiness. Leave **QA fully loaded (batch 1 + 2 + bad, pipeline run)** as the backup environment.

**Writeback (D10) — DEV in the “Bronze batch 1, run 0 not executed” state** (pack: `demos/D10/README.md`)
- [ ] **One command per environment** (idempotent; preview with `--dry-run`): `python demos/D10/d10_prepare.py --env QA --yes`, then `python demos/D10/d10_prepare.py --env DEV --yes` → each ends with `READY for D10`. Steps: bootstrap → (hyperscale) → params → dacpac → grants → items → seed reset + batch 1 → reset target → schedule disabled → preflight. Resume a failed run with `--from <step>`; skip steps with `--skip-<step>`. The checklist items below are what it does and what its preflight checks.
- [ ] **CDF on**: `nb_seed_bronze_fuel` batch=`reset`, then batch=`1` → `lh_bronze.dbo.fuel_transaction` = 50,000 rows; `SHOW TBLPROPERTIES lh_bronze.dbo.fuel_transaction` shows `delta.enableChangeDataFeed = true`; `DESCRIBE HISTORY` shows versions 0 (create) and 1 (batch 1) (`demos/D10/d10_bronze_checks.sql` cells 1a–1c).
- [ ] **Writeback target deployed**: default SQL database in Fabric `sqldb_writeback` (dacpac via `deploy/sql/deploy_sql.sh DEV --target sqldb_writeback`). **If Hyperscale is used**: `d10_prepare.py --target azure_sql` (runs `deploy/azure/deploy_writeback_hyperscale.sh`; on the first run it stops after the `hyperscale` step and prints the `server`/`database` lines for `config/environments.yml`, then `--from params`); `writeback.target_kind: azure_sql`, auto-pause **-1**, presenter IP allowed (`client_ip`), one test connection made the evening before.
- [ ] **Workspace identity user created**: the grant output (and the preflight line `sql/identity user`) lists `DEV-Shared-INGESTION-ENGINE` with `db_datareader, db_datawriter, EXECUTE wb, ALTER wb_stg`. On Fabric, the INGESTION-ENGINE identity is Contributor on its workspace (bootstrap role matrix).
- [ ] `pl_writeback`, `nb_writeback_bronze_to_sql` and the fallback `nb_d10_demo_driver` deployed; Notebook activity **Connection = workspace identity** set in the UI (if available in the tenant); `pl_writeback` schedule **disabled** (`python deploy/cicd/set_writeback_schedule.py --env DEV --disable`).
- [ ] **Writeback run 0 not yet executed**: `python demos/D10/d10_preflight.py --env DEV` → all GREEN (watermark **-1**, `wb.fuel_transaction` = **0** rows, Bronze version 1 = 50,000 rows). If not: `python demos/D10/d10_reset.py --env DEV --yes`.
- [ ] Rehearsal in **QA**: `python tests/writeback/run_writeback_check.py --env QA --reset --run-prefix D10` (or `nb_d10_demo_driver` with `reset_first = True`) → `CHECK 9 PASSED`; then `--assert-only --run-prefix D10` → W00–W06 PASS. Compare sums/checksums with `demos/D10/expected_output.md` (computed offline) and correct them if they differ. Leave QA in that end state as the D10 fallback.

**Presenter laptop**
- [ ] Python 3.11 + `pip install -r deploy/requirements.txt`, ODBC Driver 18, .NET 8 SDK, SqlPackage, Azure CLI, VS Code + SQL Database Projects + mssql extensions, Power BI Desktop (latest), DAX query view tested.
- [ ] `az login` as presenter; second terminal logged in as the deployment SP (for D9 local fallback).
- [ ] Presenter account is in `grp-fabric-dev-engineers` (member of the warehouse role `rls_bypass` in DEV), so manual proc runs and whole-table checks see all rows.
- [ ] Browser tabs pinned: the 7 workspaces (DEV), QA REPORT-BI-STANDARD, sqldb_control query editor, wh_gold query editor, sqldb_writeback query editor with `demos/D10/d10_live_queries.sql` pasted (or SSMS/VS Code on the Hyperscale server), `nb_writeback_bronze_to_sql` and `nb_seed_bronze_fuel` notebooks, a notebook with the `demos/D10/d10_bronze_checks.sql` cells, `demos/D10/expected_output.md`, GitHub repo Actions tab (or Azure DevOps Pipelines), workspace monitoring Eventhouse.
- [ ] Screenshots of every expected result in `docs/` (fallback if the network fails).
- [ ] Self-hosted runner “fabric-vnet” online (if private links are on).

**Content**
- [ ] `docs/ANSWERS.md` printed / on second screen. `docs/ARCHITECTURE.md` diagrams rendered.
- [ ] Do **not** email or message anyone from the demo tenant during the day; use the room screen only.

---

## 4. Demos

Conventions: “SQL (ctl)” = query editor on `sqldb_control`; “SQL (wh)” = query editor on `wh_gold`. Run IDs look like `RUN-20261202-153000-ab12cd34`.

### D1 — Environment & bootstrap (10:35, 10 min)

- **Goal:** show the tiered workspaces exist and are reproducible from config, with `lh_silver_sc` next to `wh_gold`.
- **Question answered:** combined Standard BI workspace + separate Regulated (Q10); the 1,000-item limit (Q3).
- **Prep (night before):** bootstrap ran for DEV/QA; `resolved.DEV.json` present.
- **Steps:**
  1. Open `config/environments.yml`: workspace templates, role matrix, connections (no secrets).
  2. Run `python deploy/bootstrap/bootstrap_fabric.py --env DEV --dry-run` → every line is “exists / no change”.
  3. Run `python deploy/bootstrap/bootstrap_fabric.py --env DEV --count-items` → items per workspace vs 1,000.
  4. In the portal, open `DEV-Shared-REPORT-DATA-STANDARD`: `wh_gold` + `lh_silver_sc` side by side; show the 6 table shortcuts.
  5. Open `config/resolved.DEV.json`: IDs and SQL endpoints used by every later step.
- **What to say:** “Workspaces, identities, roles and items are code. `lh_silver_sc` must sit in the same workspace as `wh_gold`, because three-part names only work inside one workspace. The Regulated pair exists empty from day one. Items inside an item — tables, views, procs, table shortcuts — do not count toward the 1,000-item limit; reports and semantic models do.”
- **Expected result:** dry-run shows no changes; item counts far below 1,000; shortcuts visible.
- **Recovery:** use `--offline` to show the plan without API calls; show screenshots of the workspaces.
- **Files:** `config/environments.yml`, `deploy/bootstrap/bootstrap_fabric.py`, `config/resolved.example.json`, `src/fabric/report-data-standard/lh_silver_sc.Lakehouse/*`.

### D2 — Control DB & dependencies (10:45, 25 min)

- **Goal:** move the control framework to a database and make dependencies configurable data.
- **Question answered:** control framework to a database (Q1); “dims in parallel, the fact when both finish, upstream failure stops downstream”.
- **Prep:** `sqldb_control` published and seeded (`deploy_sql.sh DEV`).
- **Steps:**
  1. SQL (ctl): `SELECT * FROM ctl.entity;` then `SELECT * FROM ctl.entity_dependency;` (rows, not code).
  2. `SELECT entity_name, wave FROM ctl.v_entity_wave ORDER BY wave, entity_name;` → wave 1: 3 dims, 2: dim_vehicle, 3: fact_fuel_txn, 4: fact_asset_snapshot.
  3. Live change: `DELETE FROM ctl.entity_dependency WHERE entity_id = (SELECT entity_id FROM ctl.entity WHERE entity_name='masterdata.dim_vehicle');` → re-query: dim_vehicle moves to wave 1. Re-run `seed/control_seed_fuel.sql` to restore.
  4. Cycle guard: run `tests/sql/control_db/tc03_cycle_detection.sql` → PASS (cycle detected, run refused, rolled back).
  5. Failure semantics without any pipeline: run `tests/sql/control_db/tc02_failure_blocks_downstream.sql`; then `SELECT * FROM ctl.run_step WHERE run_id = '<printed run>'`.
  6. Show `ctl.silver_readiness` and `ctl.usp_step_can_run` (readiness gate), and `ctl.ingest_mapping` + `nb_migrate_control_tables` (template to copy the existing lakehouse control rows).
- **What to say:** “The Bronze→Silver framework keeps running ~30 tables with no dependencies — that is just ‘everything in wave 1’. Silver→Gold adds dependency rows. A failure marks everything downstream Blocked, in the database, so the pipeline does not need to know the graph. This is Colin’s dim/fact groups + loop, generalised.”
- **Expected result:** waves 1-4; tc02/tc03 PASS; Blocked rows carry `blocked_by_entity_id`.
- **Recovery:** if the SQL editor is slow, run `python tests/run_smoke_tests.py --env DEV --only control_db` from the terminal.
- **Files:** `src/control-db/**`, `src/control-db/seed/control_seed_fuel.sql`, `tests/sql/control_db/*`, `src/fabric/report-engine/nb_migrate_control_tables.Notebook`.

### D3 — CDC-aware dimensions (11:10, 35 min)

- **Goal:** load MasterData dims from Trility-style CDC Silver (pre/post images, soft deletes): SCD1 dims, SCD2 vehicle, -1 members, atomic + idempotent.
- **Question answered:** transaction semantics (Q6); how to consume a Silver layer that keeps every change.
- **Prep:** Silver batch 1 loaded; Gold empty; readiness set.
- **Steps:**
  1. Show Silver change rows: SQL (wh) `SELECT TOP 20 * FROM lh_silver_sc.dbo.vehicle ORDER BY _commit_version DESC;`
  2. Walk through `masterdata.usp_load_dim_vehicle` (window → latest post-image per key → expire changed/deleted → insert new versions → watermark → truncate stg → log, all inside one transaction).
  3. Run the wave-1/2 procs manually: `EXEC masterdata.usp_load_dim_client 'MANUAL-1'; EXEC masterdata.usp_load_dim_driver 'MANUAL-1'; EXEC masterdata.usp_load_dim_merchant 'MANUAL-1'; EXEC masterdata.usp_load_dim_vehicle 'MANUAL-1';`
  4. `SELECT * FROM etl.v_watermark_current;` and `SELECT * FROM etl.load_log ORDER BY logged_at DESC;`
  5. Re-run the same four procs with `'MANUAL-2'` → rows_affected 0, no new watermark rows.
  6. Run `nb_seed_silver_fuel` with batch=2 (2-3 min; start it at the beginning of the demo if time is tight), mark readiness, re-run `usp_load_dim_vehicle 'MANUAL-3'` → 25 vehicles get a second version:
     `SELECT vehicle_bk, vehicle_sk, status, fuel_type, effective_from, effective_to, is_current FROM masterdata.dim_vehicle WHERE vehicle_bk IN (SELECT vehicle_bk FROM masterdata.dim_vehicle GROUP BY vehicle_bk HAVING COUNT(*) > 1) ORDER BY vehicle_bk, effective_from;`
  7. -1 members: `SELECT * FROM masterdata.dim_vehicle WHERE vehicle_sk = -1;` (IDENTITY_INSERT + DBCC CHECKIDENT RESEED in the post-deploy script).
  8. Optional (if ahead of time): `EXEC masterdata.usp_rebuild_dim_merchant_ctas 'REBUILD-1';` → CTAS + validate + sp_rename swap, surrogate keys preserved (explain the IDENTITY gotcha in the proc header).
- **What to say:** “One entity = one atomic unit: stage, merge, advance its own watermark, clean staging, commit. Not one giant transaction for the whole run. Dims run first, facts get -1 if a member is missing, re-runs are no-ops. Watermarks are append-only because Fabric Warehouse detects write-write conflicts per table — parallel dims updating one watermark row would abort each other.”
- **Expected result:** ~25 clients, ~1,500 drivers, ~300 merchants, ~2,000 vehicles (+ -1); second run 0 rows; after batch 2, 25 vehicles with 2 versions, contiguous dates.
- **Recovery:** if batch 2 is slow, switch to QA where batch 2 is pre-loaded; if a proc errors, `SELECT ERROR_MESSAGE()` context is in the THROW text — rerun is safe because nothing was committed.
- **Files:** `src/wh-gold/masterdata/**`, `src/wh-gold/etl/**`, `src/wh-gold/stg/**`, `src/wh-gold/Scripts/post/01_unknown_members.sql`, `src/fabric/demo-ingestion/nb_seed_silver_fuel.Notebook`, `tests/sql/wh_gold/t01, t02, t06`.

### D4 — fact_fuel_txn + DQ gate (12:45, 25 min)

- **Goal:** incremental fact with a DQ gate, soft deletes, late-arriving members, business logic computed once.
- **Question answered:** reporting views vs semantic models alignment (Q2, logic once in Gold); transaction semantics (Q6).
- **Prep:** dims loaded (D3), batch 2 in Silver.
- **Steps:**
  1. `EXEC fuel.usp_load_fact_fuel_txn 'MANUAL-4';` → ~51,500 rows.
  2. Deleted: `SELECT fuel_txn_bk, is_deleted, updated_run_id FROM fuel.fact_fuel_txn WHERE fuel_txn_bk IN ('FT-0000101','FT-0000202','FT-0000303');` → is_deleted = 1, rows still there.
  3. Late-arriving: `SELECT fuel_txn_bk, vehicle_bk, vehicle_sk, client_bk FROM fuel.fact_fuel_txn WHERE vehicle_bk = 'VH-90001';` → vehicle_sk -1, client_bk NULL (hidden from every business user by RLS).
  4. Run `nb_seed_silver_fuel` batch=`bad` → `EXEC fuel.usp_load_fact_fuel_txn 'MANUAL-5';` → `SELECT reason, COUNT(*) FROM dq.quarantine_fuel_txn GROUP BY reason;` (4 reasons) and `SELECT * FROM dq.check_result WHERE run_id = 'MANUAL-5';`
  5. Watermark only on success: run `tests/sql/wh_gold/t07_watermark_only_on_success.sql` → PASS.
  6. Show `client_daily_avg_ppg` / `price_per_gallon_variance_vs_client_avg` columns: computed once, reused by views and the model.
- **What to say:** “Bad rows don’t stop the business — they are quarantined with a reason and a run id, and the check results are data. If more than half the window is bad, the load aborts and everything downstream is blocked. Deletes are soft. A transaction for a vehicle we haven’t seen yet gets -1 and is re-keyed automatically later.”
- **Expected result:** quarantine has NULL_BUSINESS_KEY (2), DUPLICATE_KEY_IN_BATCH (2), NEGATIVE_GALLONS (3), UNKNOWN_MERCHANT (3); 30 good rows loaded; t07 PASS.
- **Recovery:** if `batch=bad` was already loaded, show the existing quarantine rows; if t07 fails because a hook row is left behind: `DELETE FROM etl.test_hook;`.
- **Files:** `src/wh-gold/fuel/StoredProcedures/usp_load_fact_fuel_txn.sql`, `src/wh-gold/dq/**`, `tests/sql/wh_gold/t04, t05, t07, t08`.

### D5 — Odometer: the changed-key set (13:10, 20 min)

- **Goal:** prove that a change in a joined table (odometer) updates the asset fact although the driving table (vehicle) did not change.
- **Question answered:** “How do incremental loads capture changes in joined tables when the driving table is unchanged? e.g. only odometer value and date change for Fact_Asset” (Q5).
- **Prep:** batch 2 in Silver (contains 40 odometer-only vehicles, source `telematics`).
- **Steps:**
  1. Explain the three watermarks: `SELECT * FROM etl.v_watermark_current WHERE entity_name = 'fuel.fact_asset_snapshot';`
  2. Open the proc: UNION of changed keys from vehicle, odometer_reading, fuel_transaction → recompute full rows for those keys only → MERGE → advance the 3 watermarks in the same transaction.
  3. Pick one vehicle: `SELECT TOP 1 vehicle_bk FROM lh_silver_sc.dbo.odometer_reading WHERE source = 'telematics';` then show its snapshot before (`last_odometer`, `last_odometer_ts`).
  4. `EXEC fuel.usp_load_fact_asset_snapshot 'MANUAL-6';` → result shows `changed_keys`.
  5. Show the same vehicle after: new `last_odometer`, `last_odometer_source = 'telematics'`, `updated_run_id = 'MANUAL-6'`; and `SELECT COUNT(*) FROM masterdata.dim_vehicle WHERE vehicle_bk = '<that vehicle>'` → 1 version (vehicle row unchanged).
  6. Run `tests/sql/wh_gold/t03_odometer_only_change.sql` → PASS for all 40.
- **What to say:** “The driving table doesn’t have to change. Each source has its own watermark; we union the keys that changed anywhere, recompute only those rows completely, and move all three watermarks together. Small, exact, and re-runnable.”
- **Expected result:** 40 vehicles updated via odometer_reading only; t03 PASS.
- **Recovery:** if the snapshot was already built by an earlier pipeline run, show `updated_run_id` and the watermark rows instead of before/after.
- **Files:** `src/wh-gold/fuel/StoredProcedures/usp_load_fact_asset_snapshot.sql`, `src/wh-gold/stg/Tables/asset_*.sql`, `tests/sql/wh_gold/t03_odometer_only_change.sql`.

### D6 — Parent / wave / child pipelines, failure blocking, metadata refresh (13:30, 30 min)

- **Goal:** one parent pipeline runs the whole Fuel domain from metadata; a failure blocks downstream; SQL endpoint metadata is refreshed first.
- **Question answered:** shortcut metadata refresh (Q4); control framework (Q1); success criteria 1 and 3.
- **Prep:** pipelines deployed (`deploy_items.py --env DEV`), connections bound, Gold already contains D3-D5 state (or empty — both work).
- **Steps:**
  1. Open `pl_gold_orchestrator`: `lkp_run_start` → `nb_refresh_sql_endpoint` → `lkp_max_wave` → ForEach wave (sequential) → `pl_gold_wave` (ForEach entity, parallel, batch 8) → `pl_gold_entity` (can-run → step start → proc → step end) → `lkp_run_end` → fail or refresh `sm_fuel`.
  2. Explain why a child pipeline: a ForEach cannot directly contain another ForEach, and one entity’s failure must not crash its siblings.
  3. Open `nb_refresh_sql_endpoint`: `POST .../sqlEndpoints/{id}/refreshMetadata` with `{"tables":[{"schema":"dbo","tableNames":[...]}]}`, LRO polling, fails on `Failure`.
  4. Run the orchestrator (cadence_group `daily`, run_mode `normal`) → all green; SQL (ctl) `SELECT * FROM ctl.v_run_summary ORDER BY started_at DESC;`
  5. Failure injection: run `src/control-db/seed/demo_fault_injection.sql` (@enable = 1 for dim_vehicle) → run the orchestrator with run_mode `test` → the run fails at the end (Fail activity) after finishing the independent branches.
  6. `monitoring/sql/blocked_chains.sql` → dim_vehicle Failed → fact_fuel_txn, fact_asset_snapshot Blocked; dim_client/driver/merchant Succeeded.
  7. Switch the fault off (@enable = 0), run again normally → green.
- **What to say:** “The pipeline doesn’t know the graph — it asks the database which wave is next and whether an entity may run. The first step of every Gold run refreshes the SQL endpoint metadata for exactly the Silver tables we’re about to read — this refines my earlier ‘no refresh needed’ answer: the sync is asynchronous, so we make it explicit.”
- **Expected result:** green run ~ a few minutes; injected run: 1 Failed, 2 Blocked, 3 Succeeded, pipeline status Failed with message `GOLD_RUN_FAILED`.
  Note: the warehouse proc activity retries once (30 s) before failing — safe because every proc is an idempotent atomic unit (and it absorbs transient write-write conflicts in production).
- **Recovery:** if a connection binding fails, run the procs in wave order from SQL (as in D3-D5) and show the control-plane test tc02 for blocking; if the notebook fails on permissions, run with run_mode `force` after fixing the role; if a previous run is stuck `Running`, close it: `EXEC ctl.usp_run_end @run_id = '<id>', @status = 'Failed';`
- **Files:** `src/fabric/report-engine/pl_gold_*.DataPipeline/*`, `src/fabric/report-engine/nb_refresh_sql_endpoint.Notebook`, `src/control-db/ctl/StoredProcedures/*`, `src/control-db/seed/demo_fault_injection.sql`, `monitoring/sql/blocked_chains.sql`.

### D7 — rpt views + Direct Lake model + parity (14:10, 30 min)

- **Goal:** one consumer contract for SQL tools and one Direct Lake model, with the same numbers.
- **Question answered:** reporting views vs semantic models alignment (Q2); success criterion 6.
- **Prep:** `sm_fuel` deployed and bound to the fixed-identity connection (SSO off); ReadAll on wh_gold granted to that identity.
- **Steps:**
  1. SQL (wh): `SELECT TOP 20 * FROM rpt_fuel.v_fuel_transactions;` `SELECT TOP 20 * FROM rpt_fuel.v_fuel_spend_daily ORDER BY txn_date DESC;` `SELECT TOP 20 * FROM rpt_fuel.v_asset_status;`
  2. Open `sm_fuel` (web modeling or TMDL view): expression `AzureStorage.DataLake(onelake…/wh_gold)`, tables (not views), relationships, 6 thin measures.
  3. Build the report live: card [Fuel Spend], card [Transactions], line [Fuel Spend] by `dim_date[date_value]`, bar [Out-of-Network Spend %] by `dim_client[client_name]`, table from `fact_asset_snapshot` (vehicle_bk, last_odometer, miles_since_last_fill). Save as `rpt_fuel_overview` in REPORT-BI-STANDARD.
  4. Parity: run `tests/sql/wh_gold/t09_parity_view_vs_fact.sql` (prints the totals) and `tests/dax/parity.dax` in DAX query view → same totals.
- **What to say:** “Business logic lives once, in Gold tables. The views are a thin contract for SQL tools; the model is thin measures over the same tables. Direct Lake on OneLake reads tables, never views, and never falls back to DirectQuery. That’s why the views are for SQL tools only.”
- **Expected result:** identical `Fuel Spend` overall and for CL-0001 last 30 days.
- **Recovery:** if Direct Lake on OneLake is blocked in the tenant, switch to `src/fabric/alternatives/sm_fuel.directlake-on-sql.expressions.tmdl` (DirectQuery fallback because of warehouse RLS — slower but same numbers); if binding fails, open the semantic model settings and select the connection manually.
- **Files:** `src/wh-gold/rpt_fuel/Views/*`, `src/fabric/report-bi-standard/sm_fuel.SemanticModel/**`, `tests/dax/parity.dax`, `tests/sql/wh_gold/t09_parity_view_vs_fact.sql`.

### D8 — Security once, as data (14:40, 30 min)

- **Goal:** one entitlement table drives warehouse RLS (SQL tools) and model RLS (Power BI); two test users see only their clients in both.
- **Question answered:** governance by domain without separate workspaces (Q8, partly); success criterion 7.
- **Prep:** `seed_security_demo.sql` loaded with the two test UPNs; test users in sql-consumers and fuel-readers; fuel-readers is a member of role `ClientScope`; wh_gold shared Read-only.
- **Steps:**
  1. SQL (wh): `SELECT * FROM sec.user_client;` — entitlements are rows.
  2. Show `Scripts/post/03_rls.sql`: `sec.fn_client_filter` (USER_NAME(), `rls_bypass` exemption) + `sec.client_scope_policy` on 4 tables.
  3. Show `roles/ClientScope.tmdl`: same table, `USERPRINCIPALNAME()`.
  4. Test user A (private window): SQL editor or SSMS → `tests/security/rls_check.sql` → CL-0001..0003 only; open the report → 3 clients.
  5. Test user B: same → CL-0004..0006.
  6. Model “Test as role” → `ClientScope` + other user = A → same totals as A’s SQL query.
  7. Add a row for user A (`INSERT INTO sec.user_client VALUES (LOWER('<upnA>'), 'CL-0007', 'demo', SYSUTCDATETIME());`) → user A sees CL-0007 in SQL immediately and in Power BI after the next model refresh/reframe.
- **What to say:** “Security is data. One table, two enforcement points. SQL users can only query the `rpt_fuel` contract and get warehouse RLS; Power BI users never touch the warehouse — the model reads with its own identity and applies the same entitlements. Business users never get OneLake ReadAll on Gold.”
- **Expected result:** see the expected-results table in `tests/security/README.md`.
- **Recovery:** if a test user sees everything, check they are not Contributor+ on the BI workspace and not in the engineers group; if they see nothing, check `SELECT USER_NAME()` vs the stored lower-case UPN.
- **Files:** `src/wh-gold/sec/Tables/user_client.sql`, `src/wh-gold/Scripts/post/03_rls.sql`, `05_roles_and_grants.sql`, `src/wh-gold/seed/seed_security_demo.sql`, `src/fabric/report-bi-standard/sm_fuel.SemanticModel/definition/roles/ClientScope.tmdl`, `tests/security/*`.

### D9 — Git → dacpac + fabric-cicd DEV → QA + smoke tests (15:10, 25 min)

- **Goal:** the same commit deploys DEV and then QA; SQL via DACPAC (incl. the writeback database), items via fabric-cicd; smoke tests gate the promotion.
- **Question answered:** workspace private links and deployment (Q7); API-sourced data across environments (Q11); success criterion 8.
- **Prep:** GitHub environments DEV/QA (QA with required reviewer = presenter), OIDC federated credential, self-hosted runner online; or the Azure DevOps equivalent.
- **Steps:**
  1. Show the repo layout: `src/wh-gold` + `src/control-db` (SQL projects), `src/fabric/<workspace>` (items + generated `parameter.yml`), `deploy/*`.
  2. Make a visible change: e.g. add a column alias in `rpt_fuel.v_fuel_spend_daily` or a measure description in TMDL → commit → push to `main`.
  3. Watch `fabric-deploy`: build (lint + dacpacs) → DEV (resolve, SqlPackage, fabric-cicd, smoke tests) → **approve** QA → QA.
  4. Open QA: the change is there; QA pipelines point to QA `wh_gold` (parameter.yml replaced the placeholders); `python tests/run_smoke_tests.py --env QA` table.
  5. Show `deploy/cicd/check_placeholders.py` (no real IDs in Git) and `docs/DEPLOYMENT.md` (deployment pipelines vs fabric-cicd; private links → runner in the VNet). Point at the build step that also produces `sqldb_writeback.dacpac` — it is D10's database.
- **What to say:** “Git holds code, not data or connections. Warehouse and SQL database are shells for fabric-cicd; their schema ships as DACPACs. Connections are created once per environment and injected by parameters. With private links on the data workspaces, deployment runs from inside the VNet.”
- **Expected result:** DEV and QA green; smoke tests PASS (SKIP allowed for data-dependent tests in an empty QA).
- **Recovery:** if the hosted run is blocked (network/approvals), run locally from the presenter laptop as the deployment SP: `bash deploy/sql/deploy_sql.sh QA && python deploy/cicd/deploy_items.py --env QA && python tests/run_smoke_tests.py --env QA`. If fabric-cicd fails on a connection, deploy with `--only report_bi_standard` first and bind manually.
- **Files:** `.github/workflows/*.yml`, `azure-pipelines/**`, `deploy/**`, `src/fabric/*/parameter.yml`, `tests/run_smoke_tests.py`, `docs/DEPLOYMENT.md`.

### D10 — Writeback Bronze → SQL (15:35, 20 min)

- **Goal:** a Bronze change lands in a SQL Server-type database **exactly once** — default target the Fabric SQL database `sqldb_writeback`, the same code and dacpac for Azure SQL Database Hyperscale, and a low-code path for an on-premises SQL Server.
- **Question answered:** writeback from the Fabric Bronze layer to a SQL database (`docs/ANSWERS.md` #12); check 9.
- **Demo pack:** `demos/D10/` — quick start `README.md`, `d10_prepare.py` / `d10_preflight.py` / `d10_reset.py`, `d10_live_queries.sql` (T-SQL, `-- STEP n` = the steps below), `d10_bronze_checks.sql` (Spark SQL for steps 1 and 4), `expected_output.md` (every expected output, for narrating); one-click fallback notebook `nb_d10_demo_driver`.
- **Prep (night before):** T-minus “Writeback (D10)” block: `python demos/D10/d10_prepare.py --env QA --yes` and `--env DEV --yes` (CDF on, Bronze batch 1 = 50,000 rows at version 1, target published with the workspace identity user, watermark **-1**, `pl_writeback` schedule disabled, preflight GREEN); QA rehearsed with `run_writeback_check.py --env QA --reset --run-prefix D10` and left in the end state. **At 15:30**: `python demos/D10/d10_preflight.py --env DEV` → `READY for D10` (any RED: `python demos/D10/d10_reset.py --env DEV --yes`, 5–10 min); open `nb_writeback_bronze_to_sql` and `nb_seed_bronze_fuel` and run their first cell (warms the Spark sessions); paste `d10_live_queries.sql` into the `sqldb_writeback` SQL editor; on Hyperscale, run one query against `sqldb_writeback`.
- **Steps** (run ids typed into the `run_id` parameter so the assertions find them):
  1. (1 min) Bronze (`d10_bronze_checks.sql` cells 1a–1c): `DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction` → version 1 = 50,000 rows; `SHOW TBLPROPERTIES lh_bronze.dbo.fuel_transaction` → `delta.enableChangeDataFeed = true`.
  2. (2 min) SQL (wb, `d10_live_queries.sql` `-- STEP 2`): `SELECT * FROM wb.writeback_entity;` (metadata row: source, key, staging, MERGE proc) · `SELECT * FROM wb.writeback_watermark;` → **-1** · `SELECT COUNT(*) FROM wb.fuel_transaction;` → 0. Show the 4 steps in the notebook (or the slide excerpt in `docs/WRITEBACK.md` §3).
  3. (4 min) Run `nb_writeback_bronze_to_sql` with `run_id = D10-R1` (or `pl_writeback` — then the run id is the pipeline run id) → exit JSON `rows_inserted = 50000`; `-- STEP 3`: `SELECT * FROM wb.v_writeback_status;` → watermark 1, `parity_ok = 1`.
  4. (3 min) Run `nb_seed_bronze_fuel` with `batch = mutate` → printed change feed: `insert 30, update_preimage 120, update_postimage 120, delete 15` (versions 2-4); Spark cells 4a–4d (`table_changes` of versions 2–4, BT-0000407 pre/post image); `-- STEP 4`: target unchanged until the next run.
  5. (3 min) **Failure:** run the writeback with `inject_failure = True`, `run_id = D10-FAIL` → the notebook fails (“Injected failure after MERGE and watermark update, before COMMIT”). SQL (wb, `-- STEP 5`): `SELECT TOP 3 run_id, status, from_version, message FROM wb.writeback_run ORDER BY run_log_id DESC;` → `Failed`; `SELECT last_bronze_version FROM wb.writeback_watermark;` → **still 1**; `SELECT COUNT(*) FROM wb.fuel_transaction WHERE _run_id = 'D10-FAIL';` → 0.
  6. (3 min) Run again with `run_id = D10-R2`, `inject_failure = False` → **30 inserted, 120 updated, 15 soft-deleted**; `-- STEP 6`: `SELECT transaction_id, amount, _bronze_version, _run_id FROM wb.fuel_transaction WHERE transaction_id = 'BT-0000407';` (amount +1.00) and `SELECT TOP 5 transaction_id, is_deleted, deleted_at_utc FROM wb.fuel_transaction WHERE is_deleted = 1;`.
  7. (1 min) Run `run_id = D10-R3` → `NoChange`, 0 changes, watermark unchanged (`-- STEP 7`).
  8. (2 min) Terminal: `python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10` → W00-W06 PASS; `-- STEP 8`: `wb.v_writeback_status` → 50,015 active, `parity_ok = 1`; every key once; the run log R1 → FAIL → R2 → R3.
  9. (1 min, talk) Same code to Azure SQL Hyperscale (`target_kind: azure_sql`, the same dacpac with `AllowIncompatiblePlatform`, Entra-only server, auto-pause off for the demo because Hyperscale auto-pause is preview); on-premises SQL Server via `pl_writeback_copy` (one gateway per Copy activity; a Copy job upsert with a watermark source would not carry deletes).
- **What to say:** “The watermark lives in the target database and moves in the same transaction as the MERGE — it can never run ahead of the data. If anything fails, both roll back and the next run reads the same Bronze versions again. Re-applying a change is a no-op because we compare a row hash, and deletes become soft deletes, so the database can still answer ‘what did we delete and when’. Same notebook, same dacpac for the Fabric SQL database and for Hyperscale; the target is a config value.”
- **Expected result:** run 1 = 50,000 / 0 / 0; failed run → watermark 1, 0 rows; run 2 = 30 / 120 / 15; run 3 = 0; parity: 50,015 active rows, `SUM(amount)` and checksum equal to Bronze. Detail: `docs/WRITEBACK.md` §5; every output of every step: `demos/D10/expected_output.md`.
- **Recovery:** Spark session slow → keep talking over step 2 while it starts (sessions pre-warmed at 15:30). Step-by-step runs going wrong (wrong parameter, slow sessions) → run `nb_d10_demo_driver` (one click: R1 → mutate → FAIL → R2 → R3 with the same run ids + PASS table; `reset_first = True` if DEV left the start state), then step 8. `getToken` audience refused in step 3 → re-run with `auth = service_principal` (Key Vault secrets prepared) or fall back to QA. Access denied on the target → check the grant script output / workspace role; on Hyperscale, error 40613 = resuming (the notebook retries). `mutate` refuses (“already applied”) → show the existing state with `v_writeback_status` and run the assertions with the prefix used earlier. Anything else: switch to **QA** (rehearsed end state): `-- STEP 8` queries in QA's `sqldb_writeback` + `python tests/writeback/run_writeback_check.py --env QA --assert-only --run-prefix D10`. No tenant at all: narrate from `demos/D10/expected_output.md`. After the session / between rehearsals: `python demos/D10/d10_reset.py --env DEV --yes`.
- **Files:** `demos/D10/*` (README, d10_prepare.py, d10_preflight.py, d10_reset.py, d10_live_queries.sql, d10_bronze_checks.sql, expected_output.md), `src/fabric/ingestion-writeback/nb_writeback_bronze_to_sql.Notebook`, `nb_d10_demo_driver.Notebook`, `pl_writeback.DataPipeline`, `pl_writeback_copy.DataPipeline`, `src/fabric/demo-ingestion/nb_seed_bronze_fuel.Notebook`, `lh_bronze.Lakehouse`, `src/writeback-db/**`, `deploy/azure/*`, `deploy/cicd/set_writeback_schedule.py`, `deploy/common/fabric_jobs.py`, `tests/writeback/**`, `monitoring/sql/writeback_status.sql`, `docs/WRITEBACK.md`.

### Monitoring (15:55, 10 min)

- Workspace monitoring → `monitoring/kql/failed_jobs_24h.kql` (includes the injected D6 and D10 failures), `duration_trend.kql`.
- Control DB → `monitoring/sql/run_log.sql`, `freshness_vs_sla.sql`; writeback → `monitoring/sql/writeback_status.sql` (last runs, watermark, parity).
- **Say:** “Every run leaves a row: Gold runs in `ctl.run`/`ctl.run_step`, writeback runs in `wb.writeback_run` — both queryable, both alertable.”

---

## 5. Wrap-up (16:05–16:30)

- Walk the scorecard (section 2): green / amber / red per check (1-9), with the evidence screen.
- Owners & next steps: replace synthetic Silver with Trility’s real Silver (audit-column mapping), real entitlements source for `sec.user_client`, connections and private-link runner in Wheels’ tenant, PROD environment approvals, Regulated tier plan, governance roadmap session (Microsoft to bring); writeback: which Bronze tables, which target (Fabric SQL database, Azure SQL Hyperscale or on-premises SQL Server), CDF enablement on the real Bronze (Trility), network path (managed private endpoint / gateway).

## 6. Useful one-liners

```sql
-- ctl: last runs / step detail / reset a stuck run
SELECT TOP 10 * FROM ctl.v_run_summary ORDER BY started_at DESC;
SELECT * FROM ctl.run_step WHERE run_id = '<run_id>' ORDER BY wave;
EXEC ctl.usp_run_end @run_id = '<run_id>', @status = 'Failed', @message = 'closed manually';
-- wh: watermarks, load log, quarantine
SELECT * FROM etl.v_watermark_current ORDER BY entity_name, source_object;
SELECT TOP 20 * FROM etl.load_log ORDER BY logged_at DESC;
SELECT reason, COUNT(*) FROM dq.quarantine_fuel_txn GROUP BY reason;
```

```sql
-- wb (writeback database): status, last runs, reset for a rehearsal
SELECT * FROM wb.v_writeback_status;
SELECT TOP 10 run_id, status, from_version, to_version, rows_inserted, rows_updated, rows_deleted, message FROM wb.writeback_run ORDER BY run_log_id DESC;
-- src/writeback-db/seed/reset_writeback_demo.sql  (+ nb_seed_bronze_fuel batch=reset, then batch=1)
```

```bash
python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10   # CHECK 9 after the live demo
python demos/D10/d10_preflight.py --env DEV                  # D10 ready? (exit 1 on any RED)
python demos/D10/d10_reset.py --env DEV --yes                # D10 back to the pre-demo state
python demos/D10/d10_prepare.py --env DEV --dry-run          # D10 full preparation plan
python tests/run_smoke_tests.py --env DEV --rerun          # idempotency proof (2nd pass adds 0 rows)
python deploy/bootstrap/bootstrap_fabric.py --env DEV --count-items
python deploy/cicd/check_placeholders.py
```
