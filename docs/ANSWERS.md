# Wheels’ 11 open questions + writeback — answers with live proofs

> Prepared for the December 2, 2026 build day. Each answer: **short answer**, **detail**, **proof** (the demo that shows it).
> Illustrative names and synthetic data; validate in DEV. Where Microsoft roadmap or retirement dates are mentioned,
> confirm the current status with your Microsoft team before making decisions.

| # | Question | Short answer | Proof |
|---|---|---|---|
| 1 | Move the control framework to a database? | Yes — Fabric SQL database `sqldb_control`, extended with a dependency DAG | D2, D6 |
| 2 | Reporting views vs semantic models — how to keep them aligned? | Compute logic once in Gold tables; views and measures are thin | D4, D7 |
| 3 | What counts toward the 1,000-item workspace limit? | Top-level items, including reports and semantic models; not tables/views/procs/table shortcuts inside an item | D1 |
| 4 | Do shortcuts need a metadata refresh? | Yes for T-SQL reads: call `refreshMetadata` first in every Gold run (refines our earlier “no refresh needed”) | D6 |
| 5 | Incremental loads when only a joined table changes (odometer)? | Changed-key set: per-source watermarks, union of changed keys, recompute those rows | D5 |
| 6 | Transaction semantics? | One atomic unit per entity; dims first; -1 members; idempotent re-runs; not one giant transaction | D3, D4, D6 |
| 7 | Workspace private links — meaning and impact? | Inbound access to the workspace only via private endpoint; blocks deployment pipelines; not for workspaces with semantic models; Git from approved VNet only | D9 |
| 8 | Governance by domain without separate workspaces? | Schema-per-domain grants + tags + endorsement/labels today; Fabric domains are workspace-based; roadmap session | D8 (part) |
| 9 | Kafka: batch vs streaming? | Batch is fine if it meets the freshness SLA; dedicated POC review | — |
| 10 | Combined Standard semantic-model workspace + separate Regulated? | Agree; one Gold warehouse per tier, schema per domain; `lh_silver_sc` next to `wh_gold`; MasterData to Regulated via reviewed shortcut | D1 |
| 11 | API-sourced data across environments? | Git holds code, not data: land once in a DATA workspace and shortcut it into each env, or load per env with parameterized connections | D9 |
| 12 | **Writeback**: Fabric Bronze → a SQL Server-type database? | Yes: Bronze change data feed since a watermark → staging → one-transaction MERGE + watermark; SQL database in Fabric by default, same code for Azure SQL Hyperscale; low-code Copy + same MERGE for on-premises SQL Server | D10 |

---

## 1. Moving the control framework to a database

**Short answer:** Yes. Put the control plane in a **Fabric SQL database** (`sqldb_control`, schema `ctl`) and extend it for Silver → Gold with **configurable dependencies**.

**Detail**
- A SQL database gives what a lakehouse control table cannot: enforced keys and check constraints, real transactions for run bookkeeping under concurrency, stored procedures, recursive CTEs (dependency graph), and point-in-time restore. The Bronze → Silver framework (~30 tables in parallel, no dependencies) maps to “every entity in wave 1”; Silver → Gold adds rows to `ctl.entity_dependency`.
- `ctl.v_entity_wave` computes the topological wave of each entity (recursive CTE) and `ctl.v_entity_cycle` detects cycles; `ctl.usp_run_start` refuses to start if there is a cycle or an unreachable entity.
- Runtime API used by the pipelines: `usp_run_start` → `usp_get_max_wave` → per wave `usp_get_wave_entities` → per entity `usp_step_can_run` / `usp_step_start` / `usp_step_end` → `usp_run_end`. `usp_step_end(..., 'Failed')` marks **all transitive downstream** steps `Blocked`, so “a failure upstream prevents everything downstream from running” is enforced by data, not by pipeline wiring. This generalises the “dim/fact groups + a loop” approach.
- Readiness: the Bronze → Silver framework writes `ctl.silver_readiness` (“table X complete through T”) on success; `usp_step_can_run` skips an entity whose sources are older than the run start minus the entity’s SLA.
- Migration: `ctl.ingest_mapping` is the landing table for the existing lakehouse control rows; `nb_migrate_control_tables` is a template that copies them (column names are placeholders to align with the real table).

**Proof:** D2 (waves, live dependency change, cycle test, failure-blocking test) and D6 (pipelines driven by the database).

## 2. Reporting views vs semantic models — alignment

**Short answer:** Compute shared business logic **once, in Gold tables**; keep SQL views and model measures **thin** and test parity.

**Detail**
- `fuel.fact_fuel_txn` stores `is_out_of_network`, `client_daily_avg_ppg` and `price_per_gallon_variance_vs_client_avg`, computed by the load procedure for every touched (client, product, day) group.
- `rpt_fuel` views are the consumer contract for Qlik / Tableau / CQT / ad-hoc SQL (they inherit warehouse RLS). The Direct Lake model `sm_fuel` reads the **same tables** (Direct Lake on OneLake cannot read views and does not fall back to DirectQuery) and defines only thin measures (`Fuel Spend = SUM(amount)` of non-deleted rows, etc.).
- Parity is tested: `tests/sql/wh_gold/t09_parity_view_vs_fact.sql` + `tests/dax/parity.dax`.

**Proof:** D4 (logic computed once) and D7 (same numbers in SQL and Power BI).

## 3. The 1,000-item limit

**Short answer:** The limit counts **top-level workspace items** — reports and semantic models included. **Tables, views, stored procedures and table shortcuts inside an item do not count.**

**Detail**
- A warehouse with 500 tables is one item; a lakehouse with 300 shortcuts is one item. Reports, semantic models, pipelines, notebooks each count.
- This is why “all non-regulated domain models live together” in REPORT-BI-STANDARD is safe for a long time, and why one Gold warehouse per tier with a schema per domain scales better than one warehouse per domain.
- Watch reports: they grow fastest. Mitigations: workspace folders, apps, retiring unused reports, splitting BI workspaces by tier or business area if a workspace approaches the limit.
- `bootstrap_fabric.py --count-items` prints top-level item counts per workspace.

**Proof:** D1.

## 4. Shortcut metadata refresh

**Short answer:** For T-SQL reads through a lakehouse SQL analytics endpoint, **call the refresh metadata API as the first step of every Gold run**. This refines the earlier “no refresh needed” answer.

**Detail**
- Data read by Spark or Direct Lake through a shortcut is current. But `wh_gold` procedures read Silver with three-part names (`lh_silver_sc.dbo.vehicle`), i.e. through the **SQL analytics endpoint** of `lh_silver_sc`, whose metadata sync is **asynchronous**. Right after Silver lands, a query can miss new files/columns.
- GA API: `POST https://api.fabric.microsoft.com/v1/workspaces/{workspaceId}/sqlEndpoints/{sqlEndpointId}/refreshMetadata` (long-running operation). Optional body scopes the refresh: `{"tables":[{"schema":"dbo","tableNames":["vehicle","client"]}]}` (max 25 tables per request; `recreateTables` and `timeout` are optional). The response lists `tableName`, `status` (`Success` / `Failure` / `NotRun`), `lastSuccessfulSyncDateTime`, `error`.
- `nb_refresh_sql_endpoint` refreshes exactly the tables the run needs (from `ctl.entity_source`), batches by 25, polls the operation, and **fails the run** on any `Failure` (closing the run as Failed before any entity runs). The caller needs Contributor (or higher) on the workspace holding `lh_silver_sc`.

**Proof:** D6.

## 5. Incremental loads when only a joined table changes (Fact_Asset / odometer)

**Short answer:** Use a **changed-key set**: one watermark per source, union the keys that changed in **any** source since its own watermark, recompute full rows for those keys only, MERGE, and advance all watermarks in the same transaction.

**Detail**
- `fuel.usp_load_fact_asset_snapshot` is driven by `vehicle` but also depends on `odometer_reading` and `fuel_transaction`. A new odometer reading with no vehicle change still puts that `vehicle_bk` into `stg.asset_changed_keys`, so the snapshot row is recomputed.
- Each window is bounded `(old watermark, new watermark]` so the keys and the watermark that is committed agree. Recompute uses current Silver readings and Gold facts (already DQ-gated), then MERGE updates only rows whose hash changed.
- Cost scales with the number of changed keys, not with table size.

**Proof:** D5 (40 odometer-only vehicles updated; `t03_odometer_only_change.sql`).

## 6. Transaction semantics

**Short answer:** **One atomic unit per entity** (stage → MERGE → advance own watermark → truncate staging → log → COMMIT; TRY/CATCH → ROLLBACK + THROW). Dims run before facts, facts use **-1** for missing members, re-runs are **idempotent**. Do **not** wrap the whole run in one giant transaction.

**Detail**
- Fabric Warehouse supports multi-table explicit transactions with snapshot isolation; DDL such as CREATE TABLE, CTAS, TRUNCATE and sp_rename can run inside them.
- Watermarks live **in the warehouse** (`etl.watermark`) so they commit atomically with the data; control-plane metadata lives in `sqldb_control`.
- **Write-write conflicts are detected per table** in Fabric Warehouse for UPDATE/DELETE/MERGE/TRUNCATE (first committer wins, others abort and must retry). Two consequences built into the kit: (1) watermarks are **append-only** (INSERT; current = MAX), so parallel wave-1 dims don’t collide; (2) `usp_run_start` refuses overlapping runs of the same cadence group. Procs are idempotent, so the pipeline retries them safely.
- Why not one giant transaction: long transactions hold schema locks, conflict with each other and with maintenance, and one late failure would roll back hours of good work; per-entity units plus the dependency DAG give the same consistency guarantee where it matters (nothing downstream runs on top of a failed upstream).
- Late-arriving members: a transaction for a vehicle not yet in the dimension gets `vehicle_sk = -1` (and is hidden by RLS because its client is unknown); later runs re-key it automatically. Inferred members (placeholder dimension rows) are an alternative if business users must see them immediately.

**Proof:** D3 (re-run = 0 rows), D4 (watermark unchanged after an injected failure, `t07`), D6 (failure blocks downstream).

## 7. Workspace private links — meaning and impact

**Short answer:** A workspace private link restricts **inbound** access to that workspace to a private endpoint in your VNet. Impact: **deployment pipelines are blocked**, workspaces containing **semantic models are not supported**, and **Git operations work only from the approved VNet**.

**Detail / recommendation**
- Apply private links to the **DATA and ENGINE** workspaces (where data and code live); keep **BI** workspaces (semantic models, reports) without workspace private links and protect them with tenant-level controls (Entra Conditional Access, sensitivity labels, endorsement, RLS).
- Deploy with **fabric-cicd** (Python, REST) from a **self-hosted GitHub runner / Azure DevOps agent inside the VNet** instead of deployment pipelines. fabric-cicd 1.1+ also provides configuration for per-workspace FQDN endpoints used by private-link-enabled workspaces (`configure_fabric_fqdn`; verify usage in the fabric-cicd docs for your version).
- SQL deployments (SqlPackage) and smoke tests also run from inside the VNet.

**Proof:** D9 (`.github/workflows/_deploy-env.yml` and `azure-pipelines/templates/deploy-env.yml` run on a VNet runner/agent).

## 8. Governance by domain without separate workspaces

**Short answer:** Today: **schema-per-domain** grants in the tier warehouse, **Fabric tags**, **endorsement** and **sensitivity labels**. Fabric **domains are workspace-based**, so they cannot split one shared workspace by domain. Microsoft to bring a roadmap session.

**Detail**
- Per-domain SQL permissions: one schema per domain (`masterdata`, `fuel`, `rpt_fuel`, …); grants at schema level to domain groups; RLS / CLS / DDM where needed (D8 shows the pattern once, as data).
- Discoverability: Fabric tags on items, endorsement (promoted/certified), sensitivity labels; naming conventions per domain.
- Domains: assign workspaces to domains; finer-than-workspace domain assignment is not available, which is one reason to keep Regulated separate.
- Microsoft Purview: per Microsoft’s announcement, Purview data governance capabilities (Unified Catalog / classic) are being retired with maintenance through **November 12, 2027**, as Microsoft consolidates data governance into Fabric. Plan new governance investments on Fabric-native capabilities and validate dates with your Microsoft team.
- Ontology in Fabric is in preview — interesting for a business vocabulary across domains, not yet a production dependency.
- Action: Microsoft to bring a governance roadmap session (domains, tags, catalog, ontology).

**Proof:** D8 for the security-as-data part; the rest is a roadmap discussion.

## 9. Kafka — batch vs streaming

**Short answer:** **Batch is fine if it meets the freshness SLA.** Choose streaming only for a real-time requirement; review in a dedicated POC.

**Detail**
- Start from the consumer SLA (`ctl.entity.sla_minutes`, `cadence_group` such as `micro_15m`, `hourly`): if a 15-minute micro-batch into Bronze/Silver meets it, the same framework, DQ and orchestration apply.
- If sub-minute latency or event-driven actions are required, evaluate Fabric Real-Time Intelligence (Eventstream → Eventhouse/lakehouse) in a separate POC with volumes, ordering, replay and cost.

**Proof:** none today (POC review proposed).

## 10. Combined Standard semantic-model workspace + separate Regulated

**Short answer:** **Agree.** One `REPORT-BI-STANDARD` workspace for all non-regulated domain models, a separate `REPORT-BI-REGULATED`; **one Gold warehouse per tier** with a **schema per domain**; **`lh_silver_sc` must sit next to `wh_gold`**; MasterData reaches Regulated through a **reviewed shortcut**.

**Detail**
- Cross-database T-SQL (three-part names) only works between warehouses / SQL analytics endpoints in the **same workspace** — hence `lh_silver_sc` (read-only table shortcuts to Silver) in `REPORT-DATA-STANDARD` next to `wh_gold`.
- The Regulated pair (DATA + BI) is created empty by bootstrap; it can use a separate capacity (`regulated_capacity_id`). Shared conformed dimensions (MasterData) are exposed to the Regulated warehouse via a reviewed OneLake shortcut, not copied.
- One warehouse per tier keeps item counts low (Q3) and makes cross-domain joins inside a tier possible.

**Proof:** D1.

## 11. API-sourced data across environments

**Short answer:** **Git holds code, not data.** Either **land API data once** in a DATA workspace (like the mirrored data) and **shortcut** it into each environment, or **load it per environment** with parameterized connections.

**Detail**
- Option A (recommended for reference/external data): one ingestion into e.g. `PROD-Shared-MIRRORED-DATA` (or a dedicated API landing lakehouse), then read-only OneLake shortcuts from DEV/QA/PROD consumers. Pros: one call budget, consistent data across environments, no secrets in lower environments. Cons: lower environments read production-sourced data (check classification).
- Option B (when environments must call different API endpoints/tenants): the same pipeline per environment, with the connection (Fabric connection id) and base URL parameterized in `parameter.yml`.
- Example shortcut definition: `deploy/examples/api_data_shortcut.json`; details in `docs/DEPLOYMENT.md`.

**Proof:** D9 (documentation + example).

## 12. Writeback from the Bronze layer to a SQL Server-type database

**Short answer:** **Yes, exactly once, with one pattern for every target.** Turn on Delta **change data feed** on the Bronze
table, read the changes since a **watermark kept in the target database**, land them in a staging table, and apply them with
**one stored procedure that MERGEs and advances the watermark in the same transaction**. Default target: **SQL database in
Fabric** (`sqldb_writeback`, next to Bronze in INGESTION-ENGINE); the same notebook and the same dacpac target **Azure SQL
Database Hyperscale**; an on-premises **SQL Server** can use a low-code Copy activity + the same procedure.

**Detail**
- Steps: (1) watermark via the Spark connector for SQL databases (Entra pass-through); (2) `readChangeFeed` from
  `watermark + 1`, last change per key, pre-images dropped, deletes → `is_deleted = 1`; (3) staging write with
  `truncate` + `reliabilityLevel = NO_DUPLICATES`; (4) `EXEC wb.usp_merge_fuel_transaction` over JDBC. No new version → 0 changes.
- Exactly once: MERGE and watermark commit together (a failure rolls both back and the next run catches up), replays are no-ops
  (rows at or below the watermark are ignored; updates only when the row hash or delete flag changed), deletes are soft.
- Metadata-driven: `wb.writeback_entity` (source, key, staging, MERGE procedure, hash columns); run log `wb.writeback_run`;
  status and parity view `wb.v_writeback_status`.
- Hyperscale: serverless with small vCores, Entra-only authentication, public endpoint + “Allow Azure services” for the demo,
  private endpoint + Fabric managed private endpoint for production. **Hyperscale serverless auto-pause is a preview feature
  (minimum delay 60 minutes)**, so the kit sets auto-pause off explicitly for the demo
  (https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-auto-pause-resume).
- On premises: `pl_writeback_copy` — Copy activity through an **on-premises data gateway** (one gateway per Copy activity) into
  `wb_stg`, then the same procedure. A **Copy job with Upsert** is the no-code option, but with a watermark source it does
  **not propagate deletes**; Copy job CDC mode handles deletes for supported pairs.
- Ownership: CDF must be enabled on the real Bronze tables by the Bronze framework owner (Trility); changes are captured only
  from the version where CDF was turned on.

**Proof:** D10 — run 1 = 50,000 inserted; after `mutate`, run 2 = 30 inserted / 120 updated / 15 soft-deleted; run 3 = 0 changes;
an injected failure leaves the watermark unchanged and the next run catches up; target = Bronze on rows, `SUM(amount)` and a
row-hash checksum. Details: `docs/WRITEBACK.md`, `tests/writeback/`.
