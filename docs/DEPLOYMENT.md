# Deployment guide (illustrative)

## 1. What deploys what

| Layer | Source | Tool | Notes |
|---|---|---|---|
| Workspaces, roles, workspace identities, item shells (`lh_silver`, `lh_silver_sc`, `wh_gold`, `sqldb_control`), table shortcuts | `config/environments.yml` | `deploy/bootstrap/bootstrap_fabric.py` (Fabric REST) | idempotent; writes `config/resolved.<ENV>.json` |
| `wh_gold` schema (tables, procs, views) + post-deploy (unknown members, calendar, RLS, DDM, grants) | `src/wh-gold` (SDK-style SQL project) | `dotnet build` → DACPAC → **SqlPackage** (`deploy/sql/deploy_sql.sh` / `.ps1`) | DSP `SqlDwUnifiedDatabaseSchemaProvider` |
| `sqldb_control` schema (ctl) + seed | `src/control-db` | DACPAC → SqlPackage, then `run_sql.py` | DSP `SqlDbFabricDatabaseSchemaProvider` |
| Pipelines, notebooks | `src/fabric/report-engine` | **fabric-cicd** `publish_all_items` / `unpublish_all_orphan_items` | `parameter.yml` per folder |
| Semantic model `sm_fuel` (TMDL) | `src/fabric/report-bi-standard` | fabric-cicd (+ `semantic_model_binding`) | deploy BEFORE report-engine |
| Demo Silver lakehouse + seed notebook | `src/fabric/demo-ingestion` | fabric-cicd (`--include-demo`) | demo tenant only |
| `lh_silver_sc` shortcuts via fabric-cicd (optional) | `src/fabric/report-data-standard` | fabric-cicd + `enable_shortcut_publish` (`--with-shortcuts`) | default: bootstrap manages shortcuts |
| Writeback database `sqldb_writeback` (wb, wb_stg) + grants | `src/writeback-db` | DACPAC → SqlPackage (`deploy_sql.* --target sqldb_writeback`, included in `all` when `writeback.enabled`), then `post-deploy/grant_writeback_identity.sql` | DSP `SqlDbFabricDatabaseSchemaProvider`; Azure SQL target adds `/p:AllowIncompatiblePlatform=True` |
| Writeback shells | `config/environments.yml` → `writeback` | `bootstrap_fabric.py` (`lh_bronze` demo, `sqldb_writeback` when `target_kind: fabric_sqldb`) | INGESTION-ENGINE identity = Contributor on its workspace |
| Azure SQL Hyperscale (writeback option) | `deploy/azure/writeback_hyperscale.bicep` | `deploy/azure/deploy_writeback_hyperscale.sh` (az CLI) | Entra-only, serverless `HS_S_Gen5`, auto-pause off by default |
| Writeback notebook + pipelines | `src/fabric/ingestion-writeback` | fabric-cicd (when `writeback.enabled`; `pl_writeback_copy` only with a gateway connection) | schedule: `deploy/cicd/set_writeback_schedule.py` (disabled by default) |
| Demo Bronze + seed | `src/fabric/demo-ingestion` (`lh_bronze`, `nb_seed_bronze_fuel`) | fabric-cicd (`--include-demo`) | demo tenant only |

Versions used when writing the kit: **fabric-cicd 1.4.0** (pinned `>=1.4,<2`), **Microsoft.Build.Sql 2.3.0**
(2.4.0 was released end of November 2026 and can be used after a DEV build), **.NET 8 SDK**, **SqlPackage 170.x**
(dotnet tool `microsoft.sqlpackage`), **Python 3.11**, **ODBC Driver 18 for SQL Server**.

### Why the SQL projects ship as DACPACs
fabric-cicd deploys **only the item shell** for Warehouse and SQL Database items; their DDL must be deployed separately
(DACPAC via SqlPackage, or dbt). Newer fabric-cicd versions add an opt-in feature flag for Warehouse SQL project deployment
(`enable_warehouse_definition_publish`); the kit keeps SqlPackage because it gives pre/post-deployment scripts, SQLCMD variables
and explicit publish options (`DropObjectsNotInSource=False`, `IgnorePermissions=True`, `IgnoreRoleMembership=True`,
`BlockOnPossibleDataLoss=True`).

### Order of a full environment build
1. `python deploy/bootstrap/bootstrap_fabric.py --env DEV` (creates everything; shortcuts warn until Silver exists)
2. Create the 4 connections, fill `config/environments.yml`, `python deploy/cicd/generate_parameter_files.py`
3. `bash deploy/sql/deploy_sql.sh DEV` (or `./deploy/sql/deploy_sql.ps1 -Env DEV`)
4. `python deploy/cicd/deploy_items.py --env DEV --include-demo`
5. Demo tenant: run `nb_seed_silver_fuel` (batch=1), then `bootstrap_fabric.py --env DEV --steps shortcuts,resolve`
6. Manual grants (docs/PLACEHOLDERS.md section C), `deploy_sql.sh DEV --target wh_gold --seed-security`
7. Run `pl_gold_orchestrator`; `python tests/run_smoke_tests.py --env DEV --rerun --check-shortcuts --writeback`
8. Writeback: Notebook activity connection (workspace identity) in `pl_writeback`; `set_writeback_schedule.py --env DEV`;
   `nb_seed_bronze_fuel` batch=reset then 1; rehearse with `tests/writeback/run_writeback_check.py --env QA --reset`

## 2. Deployment pipelines vs fabric-cicd

| | Fabric deployment pipelines | fabric-cicd (this kit) |
|---|---|---|
| Model | promote content stage → stage inside Fabric | deploy from Git with Python (REST APIs) |
| Source of truth | the workspace of the previous stage | the Git repository (same commit for every env) |
| Parameterization | deployment rules (limited per item type) | `parameter.yml`: find/replace, JSONPath, dynamic `$workspace` / `$items` variables, semantic model binding |
| Approvals / gates | Fabric UI | GitHub environments / Azure DevOps checks |
| SQL schema | not for Warehouse DDL changes in all cases | DACPAC (SqlPackage) in the same run |
| Private links | **blocked** for workspaces with workspace private links | works from a runner/agent inside the approved VNet |
| Best for | simple BI content promotion | engineering teams, multi-workspace topologies, private networking |

Recommendation for Wheels: **fabric-cicd + DACPAC from Git**, run by a self-hosted runner/agent in the approved VNet.

## 3. Workspace private links

- Meaning: the workspace accepts inbound traffic only through its private endpoint (approved VNet); public access is denied.
- Impact: **deployment pipelines are blocked** for those workspaces; workspace private links are **not supported for
  workspaces containing semantic models**; **Git operations are only possible from the approved VNet**.
- Kit pattern:
  - Private links on **DATA** and **ENGINE** workspaces; **BI** workspaces stay without workspace private links (semantic models).
  - CI/CD jobs run on **self-hosted** runners/agents in the VNet (`runs-on: [self-hosted, fabric-vnet]`, pool `fabric-vnet-pool`).
  - fabric-cicd (1.1+) supports per-workspace FQDN endpoints for private-link-enabled workspaces (`configure_fabric_fqdn`);
    check the fabric-cicd docs of the version you pin for exact usage.
  - SqlPackage and the smoke tests connect to the warehouse / SQL database endpoints from the same VNet.

## 4. Connections are not source-controlled
Create once per environment (Manage connections and gateways), share with the deployment SP and the pipeline identity,
paste the ids into `config/environments.yml`, regenerate `parameter.yml`.

| Connection | Type | Auth | Used by |
|---|---|---|---|
| sqldb_control | SQL database (Fabric) | Workspace identity of REPORT-ENGINE | pipelines (Lookup / Stored procedure) |
| wh_gold | Warehouse | Workspace identity of REPORT-ENGINE (member of `rls_bypass`) | pipelines |
| powerbi | Power BI semantic model refresh | Workspace identity / SP | `refresh_sm_fuel` activity |
| sm_fuel fixed identity | cloud connection for Direct Lake (OneLake) | Workspace identity of REPORT-BI-STANDARD or SP, **SSO off** | `semantic_model_binding` |

## 5. External API-sourced data across environments

Git holds **code**, not data. Two patterns:

**A. Land once, shortcut everywhere (recommended for reference / external data)**
1. One pipeline (in an ingestion workspace) calls the API and lands Delta tables in a DATA workspace lakehouse
   (e.g. `PROD-Shared-MIRRORED-DATA/lh_api_landing`).
2. Each environment reads it through a **read-only OneLake shortcut** created next to its consumers
   (e.g. into `lh_silver_sc` in `<ENV>-Shared-REPORT-DATA-STANDARD`).
3. Example definition: `deploy/examples/api_data_shortcut.json` (body of `POST /v1/workspaces/{ws}/items/{lakehouse}/shortcuts`).

**B. Load per environment**
- Same pipeline in every ENGINE workspace; the Fabric connection id (and base URL, if parameterized) differ per env
  and are injected by `parameter.yml` (`find_replace` / `key_value_replace`).
- Use when lower environments must call sandbox endpoints or must not see production data.

Decision criteria: data classification, API call budget/cost, need for identical data across envs, secrets exposure.

## 6. Audit column mapping (real Silver)
The T-SQL uses canonical CDC column names (`_change_type`, `_commit_version`, `_commit_timestamp`, `_is_deleted`) and
values (`insert`, `update_preimage`, `update_postimage`, `delete`). If the partner framework uses other names/values:
- preferred: create views in the `lh_silver_sc` SQL analytics endpoint that alias the real columns to the canonical ones
  and point the procs’ three-part names at those views, **or**
- replace the names in `src/wh-gold/**/StoredProcedures/*.sql` and `src/wh-gold-refs/lh_silver_sc/**` (one consistent edit), then rebuild.
Record the mapping in `config/environments.yml → kit.audit_columns`.

## 7. Rollback
- Items: redeploy the previous commit (fabric-cicd deploys full definitions every time).
- SQL: redeploy the previous DACPAC; data changes are additive by design (no physical deletes in the procs).
- Data: Fabric Warehouse time travel / restore points; sqldb_control point-in-time restore.

## 8. Writeback Bronze → SQL database

- **Default target — SQL database in Fabric** `sqldb_writeback` in INGESTION-ENGINE: shell by bootstrap, schema by the
  `sqldb_writeback` dacpac, grants by `grant_writeback_identity.sql`. Config `server/database: auto`.
- **Option — Azure SQL Database Hyperscale**: fill `writeback.azure_sql`, run `deploy/azure/deploy_writeback_hyperscale.sh <ENV>`
  (`--what-if` first), set `target_kind: azure_sql` and the printed server/database, regenerate parameter files, then
  `deploy_sql.sh <ENV> --target sqldb_writeback` (or the script's `--with-schema`). The same dacpac is published with
  `/p:AllowIncompatiblePlatform=True` — SqlPackage otherwise refuses a target-platform mismatch.
- **Hyperscale serverless auto-pause is a preview feature** (minimum delay 60 minutes; CLI/PowerShell/REST default 60 when
  omitted): the template sets `autoPauseDelay` explicitly, `-1` by default.
- **Network**: demo = public endpoint + “Allow Azure services”. Production = `publicNetworkAccess: Disabled`, private endpoint,
  and a Fabric managed private endpoint so Spark reaches the server privately; the CI runner needs line of sight too.
- **Identity**: `CREATE USER [<INGESTION-ENGINE workspace name>] FROM EXTERNAL PROVIDER` (interactive) or `WITH SID = <application id>,
  TYPE = E` (service principal / CI) → `db_datareader`, `db_datawriter`, `EXECUTE ON SCHEMA::wb`, `ALTER ON SCHEMA::wb_stg`.
- **On premises**: `pl_writeback_copy` (Copy via on-premises data gateway + the same MERGE procedure); one gateway per Copy
  activity; publish the same dacpac to SQL Server 2017+.
- Details, expected numbers and what is not validated: `docs/WRITEBACK.md`.
