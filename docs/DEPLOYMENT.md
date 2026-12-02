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
0. Laptop: `az login`; on Windows PowerShell 7 activate the venv. The kit signs in with the **Azure CLI** by default
   (section 9) — no `AZURE_TOKEN_CREDENTIALS` needed any more on Azure Arc-enabled machines.
1. `python deploy/bootstrap/bootstrap_fabric.py --env DEV` (creates everything; shortcuts warn until Silver exists)
2. Create the 4 connections (**types and auth in section 4**), fill `config/environments.yml`,
   `python deploy/cicd/generate_parameter_files.py`
3. `bash deploy/sql/deploy_sql.sh DEV --seed-security` (or `./deploy/sql/deploy_sql.ps1 -Env DEV -SeedSecurity`) — your account
   must **not** be in the SQL consumers group (the script now stops early if it is)
4. `python deploy/cicd/deploy_items.py --env DEV --include-demo`
5. Demo tenant: run `nb_seed_silver_fuel` (batch=1), then `bootstrap_fabric.py --env DEV --steps items,shortcuts,resolve`
   (expect six `shortcut Tables/dbo/<table> ok` lines), then mark Silver ready (`src/control-db/seed/demo_mark_silver_ready.sql`)
6. Manual one-time steps: section 10 checklist (shares, ReadAll, ClientScope members, monitoring, backup report, test users)
7. Run `pl_gold_orchestrator`; `python tests/run_smoke_tests.py --env DEV --rerun --check-shortcuts --writeback`
8. Writeback: `python demos/D10/d10_prepare.py --env DEV --yes` (or the individual steps in section 8);
   rehearse with `tests/writeback/run_writeback_check.py --env QA --reset`

Errors met during the first tenant deployment and their fixes: section 11.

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
| sqldb_control | SQL database (Fabric) | **Organizational account (OAuth 2.0)**; pipeline Lookup / Stored procedure on this connector support no other auth | pipelines (Lookup / Stored procedure) |
| wh_gold | Warehouse | **Organizational account (OAuth 2.0)**, same reason; the account must be a member of `rls_bypass` | pipelines |
| powerbi | **Create it from the activity itself**: pl_gold_orchestrator → if_run_failed → False → refresh_sm_fuel → Settings → Connection → **+ New** | OAuth 2.0 (or Service principal) | `refresh_sm_fuel` activity. Do NOT create it from Manage connections as "Power BI semantic models": that kind (PowerBIDatasets) is rejected at run time with "PowerBIDatasets Connector kind is not valid for PBISemanticModelRefresh Activity". The connection holds only credentials, so one connection can serve DEV and QA. |
| sm_fuel fixed identity | **Azure Data Lake Storage Gen2** pointing at OneLake (`https://onelake.dfs.fabric.microsoft.com`, path `/<workspace>/<wh_gold item>`) | Workspace identity of REPORT-BI-STANDARD or SP, **SSO off** | `semantic_model_binding` (there is no "Direct Lake" connection type in the list) |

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

## 9. Presenter laptop sign-in

- Every script signs in with the **Azure CLI** (`az login`; `azure/login` OIDC in GitHub Actions; AzureCLI@2 in Azure DevOps).
- `DefaultAzureCredential` is opt-in: `KIT_CREDENTIAL=default`. Reason: on an Azure Arc-enabled (or Azure-hosted) laptop its
  managed-identity probe answers first and fails before it ever reaches `az login`.
- `deploy_items.py` now defaults to `--credential cli`.
- New PowerShell window: `cd <kit>; .\.venv\Scripts\Activate.ps1` — nothing else to set.

## 10. Post-deployment manual checklist (per environment)

| # | Step | Where | Why |
|---|---|---|---|
| 1 | Share `wh_gold` → `grp-fabric-<env>-sql-consumers`, **Read** only (no extra boxes) | wh_gold → Share | SQL users reach only the `rpt_fuel` contract; warehouse RLS applies |
| 2 | **ReadAll** on `wh_gold` for the REPORT-BI-STANDARD workspace identity | wh_gold → Manage permissions | `sm_fuel` reads OneLake with that fixed identity (SSO off) |
| 3 | **ReadAll** on `lh_silver` for the REPORT-ENGINE workspace identity | lh_silver → Manage permissions | the Gold procs read Silver through the `lh_silver_sc` shortcuts |
| 4 | `sm_fuel` → Security → **ClientScope** → add `grp-fabric-<env>-fuel-readers` | semantic model | role members are not source-controlled; RLS applies to Viewers only |
| 5 | `sm_fuel` → Settings → Gateway and cloud connections → mapped to `<ENV>-sm_fuel` | semantic model | fabric-cicd binds it when the connection id is in config; check once |
| 6 | Workspace monitoring: REPORT-ENGINE → Monitoring → Eventhouse in this item → **turn on collection**; INGESTION-ENGINE → send to the REPORT-ENGINE item | workspace settings | collection starts only when turned on; one database for Gold and writeback failures |
| 7 | Backup report `rpt_fuel_overview_backup` (5 visuals, `docs/DEMO-SCRIPT.md` P5) | REPORT-BI-STANDARD | the kit ships the model only (the report is built live in D7); D8 test users need a report |
| 8 | Test users A/B: in fuel-readers + sql-consumers, **not** engineers, MFA done; `sec.user_client` has their lower-case UPNs | Entra + wh_gold | D8 proves one entitlement table drives SQL and Power BI RLS |
| 9 | Presenter in `grp-fabric-<env>-engineers` (member of `rls_bypass`), **not** in sql-consumers | Entra | whole-table checks and smoke tests see every row; DENY on `sec` never hits you |
| 10 | Optional: `pl_writeback` Notebook activity → Connection = workspace identity | pipeline | only if D10 runs through the pipeline rather than the notebook |

## 11. Troubleshooting — errors met during the first tenant deployment (Dec 1, 2026)

| Symptom | Cause | Fix (status in this kit) |
|---|---|---|
| Python scripts fail to get a token on the presenter laptop (managed identity / Arc endpoint errors) | `DefaultAzureCredential` tries the Arc managed identity first | Kit now uses the Azure CLI by default (section 9) |
| `sqldb_writeback.sqlproj(13,43): error MSB4025 An XML comment cannot contain '--'` | a command-line flag inside an XML comment | Fixed in the project file |
| `The SELECT permission ... was denied on the object 'user_client' ... schema 'sec'. (373)` during `-SeedSecurity` | signed-in account is in the SQL consumers group (DENY on schema `sec` beats workspace Admin) | Leave the consumers group, `az logout; az login`, resume with `-Target wh_gold -SeedSecurity -SkipBuild`. `run_sql.py` now checks membership first and prints this hint |
| `connection_id for environment 'PROD' is not a valid GUID: '<PROD_CONN_SM_FUEL_ID>'` | fabric-cicd validates every environment listed in `semantic_model_binding` | Fixed: environments with a placeholder connection are left out of the binding |
| `The 'Gallons' measure cannot be created because a column with the same name already exists` | measure and column names are case-insensitive in a model | Fixed: measure renamed **Total Gallons** (Avg Price per Gallon updated) |
| No "Direct Lake" type when creating the `sm_fuel` connection | Direct Lake on OneLake uses a storage connection | **Azure Data Lake Storage Gen2**, `https://onelake.dfs.fabric.microsoft.com`, path `/<workspace>/<wh_gold item>`, workspace identity, SSO off (section 4) |
| `lkp_run_start` stays **Queued** | Lookup / Stored procedure on SQL database and Warehouse connectors accept only Organizational account | Switch `sqldb_control` and `wh_gold` connections to **OAuth 2.0** (section 4) |
| `nb_refresh_sql_endpoint`: `DeltaTableNotFound ... Tables\dbo\<table>\_delta_log` for 6 tables | the `lh_silver_sc` shortcuts were never created (`--steps shortcuts` alone skipped the lakehouse lookup) | Fixed in bootstrap; use `--steps items,shortcuts,resolve` after the Silver seed |
| Every shortcut line says `PLAN` and none is created | same as above | Same fix; bootstrap now warns `Shortcut ... NOT created` |
| `FileNotFoundError` from `run_sql.py` | the script file does not exist (paths are relative to the kit root) | `run_sql.py` now says so explicitly |
| `PowerBIDatasets Connector kind is not valid for PBISemanticModelRefresh Activity` | the refresh connection was created as "Power BI semantic models" in Manage connections | Create it with **+ New** inside `refresh_sm_fuel` → Settings → Connection (OAuth 2.0), paste its id as `connections.powerbi` (section 4) |
| Writeback grant fails creating the identity user (`FROM EXTERNAL PROVIDER`) | the signed-in user cannot read the directory | Kit now uses `WITH SID` by default when the identity app id is resolved |
| Test user sees **all** clients | user is Contributor+ on the BI workspace or in the engineers group | Viewer only, not in engineers |
| Test user sees **nothing** | `SELECT USER_NAME()` differs from the stored UPN | store the lower-case UPN in `sec.user_client` |
| A redeploy deletes a report built in the service (`rpt_fuel_overview`) | the unpublish protection treated every `rpt_fuel*` item as kit-owned, but the kit ships no report | Fixed: only `sm_fuel` is kit-owned in REPORT-BI-STANDARD; service-built reports are never unpublished |
| Test users see everything / ClientScope empty after a redeploy of `sm_fuel` | role members live in the service, not in the TMDL | re-add `grp-fabric-<env>-fuel-readers` to ClientScope after any `sm_fuel` redeploy |
