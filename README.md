# Wheels Fuel E2E kit — Microsoft Fabric build day (December 2, 2026)

> **Demo day:** run the demos from [`docs/DEMO-SCRIPT.md`](docs/DEMO-SCRIPT.md). Deployment errors met on the first tenant and their fixes: [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md) §11.

> **Disclaimer — illustrative names and synthetic data; validate in DEV before use; not Wheels’ actual model.**
> All clients, vehicles, drivers, merchants and transactions are generated and fictitious. Workspace and item names follow the tiered
> design discussed in November 2026. Partner-built Bronze/Silver (Trility) is represented by a demo stand-in.

**Goal of the day: “Fuel domain, end to end, working by 16:00”** — Silver → Gold warehouse → Direct Lake semantic model → report,
orchestrated from metadata, secured once as data, and deployed DEV → QA from Git.

- Demo script with agenda, steps, expected results and recovery plans: **[docs/RUNBOOK.md](docs/RUNBOOK.md)**
- Wheels’ 11 open questions, answered with live proofs: **[docs/ANSWERS.md](docs/ANSWERS.md)**
- Writeback Bronze → SQL database (D10, check 9): **[docs/WRITEBACK.md](docs/WRITEBACK.md)**; ready-to-run demo pack: **[demos/D10/README.md](demos/D10/README.md)**
- Diagrams: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) · Deployment: [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) · Values to fill: [docs/PLACEHOLDERS.md](docs/PLACEHOLDERS.md)

## What is in the kit

| Area | Content |
|---|---|
| Gold warehouse `wh_gold` | SDK-style SQL project: schemas `stg, masterdata, fuel, dq, sec, rpt_fuel, etl`; CDC-aware SCD1/SCD2 dimension procs; incremental fact with DQ gate; multi-source asset snapshot (changed-key set); CTAS + swap rebuild; append-only watermarks; RLS/DDM/CLS; consumer views |
| Control framework `sqldb_control` | SDK-style SQL project (schema `ctl`): entities, dependency DAG (waves, cycle detection), sources, Silver readiness, runs/steps with downstream blocking, fault injection, ingest-mapping landing table, seed for Fuel |
| Fabric items (Git format) | `pl_gold_orchestrator` → `pl_gold_wave` → `pl_gold_entity`; `nb_refresh_sql_endpoint` (refreshMetadata API); `nb_migrate_control_tables` (template); `sm_fuel` TMDL (Direct Lake on OneLake, dynamic RLS); demo `lh_silver` + `nb_seed_silver_fuel`; `lh_silver_sc` shortcuts |
| Writeback Bronze → SQL | Demo `lh_bronze` (CDF on) + `nb_seed_bronze_fuel`; `nb_writeback_bronze_to_sql` (change data feed → staging → one-transaction MERGE + watermark) + `pl_writeback`; SQL project `sqldb_writeback` (schemas `wb`, `wb_stg`) for the **Fabric SQL database (default)** and **Azure SQL Hyperscale** (same dacpac, Bicep + az CLI); low-code `pl_writeback_copy` for on-premises SQL Server |
| Deployment | `bootstrap_fabric.py` (REST, idempotent), `deploy_sql.sh` / `.ps1` (dacpac + SqlPackage + seeds/grants), `deploy_items.py` (fabric-cicd), generated `parameter.yml`, `deploy/azure` (Hyperscale option), `set_writeback_schedule.py`, GitHub Actions + Azure DevOps |
| Tests & monitoring | SQL assertions (THROW on failure), control-plane failure test, DAX parity query, RLS test guide, smoke-test runner, writeback CHECK 9 runner + assertions, KQL (workspace monitoring) and SQL (control DB, writeback) monitoring queries, offline lint |

## Prerequisites

- **Fabric capacity (F SKU)** per environment (optional separate capacity for the Regulated tier).
- **Tenant settings**: service principals can use Fabric APIs; workspace identity enabled; Git integration enabled; users can
  create Fabric items; (if used) workspace private links for DATA/ENGINE workspaces.
- **Entra**: groups `grp-fabric-{env}-engineers`, `grp-fabric-{env}-fuel-readers`, `grp-fabric-{env}-sql-consumers`; a
  **deployment service principal** (federated credential for GitHub OIDC or an Azure DevOps workload-identity service connection);
  two test users for RLS.
- **Tools**: Python **3.11** + `pip install -r deploy/requirements.txt` (azure-identity, requests, PyYAML, pyodbc, **fabric-cicd 1.4**),
  **ODBC Driver 18 for SQL Server**, **.NET 8 SDK** (Microsoft.Build.Sql 2.3.0 SQL projects), **SqlPackage** (`dotnet tool install -g microsoft.sqlpackage`),
  Azure CLI (+ Bicep, installed on demand by `az`, only for the Azure SQL Hyperscale writeback option), Power BI Desktop / web modeling for the live report.
- **Writeback (D10)**: Fabric Spark runtime with the built-in Spark connector for SQL databases; for the Hyperscale option an Azure
  subscription and an Entra group as SQL admin; for the on-premises option an on-premises data gateway.
- **Network**: if workspace private links are enabled, run deployments from a self-hosted runner/agent in the approved VNet.

## Quick start (in order)

```bash
# 0. fill config/environments.yml (docs/PLACEHOLDERS.md) and log in
az login            # or: az login --service-principal ... / OIDC in CI
pip install -r deploy/requirements.txt
python tests/lint_kit.py                                      # offline sanity check

# 1. environments, roles, identities, item shells, resolved ids
python deploy/bootstrap/bootstrap_fabric.py --env DEV --dry-run
python deploy/bootstrap/bootstrap_fabric.py --env DEV

# 2. create the 4 Fabric connections, paste their ids, regenerate parameter files
python deploy/cicd/generate_parameter_files.py

# 3. SQL: build dacpacs, publish wh_gold + sqldb_control, seed control framework
bash deploy/sql/deploy_sql.sh DEV            # PowerShell: ./deploy/sql/deploy_sql.ps1 -Env DEV

# 4. Fabric items with fabric-cicd (model first, then engine; demo Silver folder on demo tenants)
python deploy/cicd/deploy_items.py --env DEV --include-demo

# 5. demo tenant: seed Silver (run nb_seed_silver_fuel with batch=1), then create shortcuts + resolve
python deploy/bootstrap/bootstrap_fabric.py --env DEV --steps items,shortcuts,resolve

# 6. manual grants (docs/PLACEHOLDERS.md section C) + demo entitlements for the two test users
bash deploy/sql/deploy_sql.sh DEV --target wh_gold --seed-security --skip-build

# 7. run pl_gold_orchestrator (cadence_group=daily, run_mode=normal), then:
python tests/run_smoke_tests.py --env DEV --rerun --check-shortcuts

# 8. writeback (D10): one idempotent command per environment brings it to "ready for D10" (demos/D10/README.md):
#    dacpac + identity grants + items + Bronze seed reset/batch 1 + target reset + schedule disabled + preflight
python demos/D10/d10_prepare.py --env QA --dry-run
python demos/D10/d10_prepare.py --env QA --yes
python tests/writeback/run_writeback_check.py --env QA --reset --run-prefix D10   # rehearse CHECK 9; QA stays the fallback
python demos/D10/d10_prepare.py --env DEV --yes
python demos/D10/d10_preflight.py --env DEV                                       # at 15:30: READY for D10
#    Azure SQL Hyperscale option instead of the Fabric SQL database (set writeback.target_kind: azure_sql first):
python demos/D10/d10_prepare.py --env DEV --target azure_sql --yes   # runs deploy/azure/deploy_writeback_hyperscale.sh
```

Then follow [docs/RUNBOOK.md](docs/RUNBOOK.md) (batch=2, batch=bad, batch=late, fault injection, RLS tests, DEV → QA).

## Folder map

```
config/                      environments.yml (no secrets), resolved.example.json (bootstrap output shape)
deploy/bootstrap/            bootstrap_fabric.py (+ requirements.txt)
deploy/sql/                  deploy_sql.sh, deploy_sql.ps1, run_sql.py
deploy/cicd/                 deploy_items.py (fabric-cicd), generate_parameter_files.py, check_placeholders.py
deploy/common/               shared helpers: config, SQL with Entra token, placeholder registry, Fabric jobs + OneLake (fabric_jobs.py)
deploy/examples/             api_data_shortcut.json (API data across environments)
deploy/azure/                writeback_hyperscale.bicep + deploy_writeback_hyperscale.sh (Azure SQL Hyperscale writeback option)
src/wh-gold/                 wh_gold.sqlproj (Fabric Warehouse) + Scripts (pre/post deploy) + seed (demo security, reset)
src/wh-gold-refs/            lh_silver_sc reference project (build-time validation of 3-part names; never deployed)
src/control-db/              sqldb_control.sqlproj (Fabric SQL database) + seed (Fuel registration, readiness, fault injection, reset)
src/writeback-db/            sqldb_writeback.sqlproj (wb, wb_stg) - one dacpac for Fabric SQL database and Azure SQL + grants + reset
src/fabric/report-engine/    pipelines + notebooks (+ parameter.yml)          -> {ENV}-Shared-REPORT-ENGINE
src/fabric/report-bi-standard/ sm_fuel.SemanticModel (TMDL) (+ parameter.yml)  -> {ENV}-Shared-REPORT-BI-STANDARD
src/fabric/report-data-standard/ lh_silver_sc.Lakehouse + shortcuts (opt-in)   -> {ENV}-Shared-REPORT-DATA-STANDARD
src/fabric/demo-ingestion/   lh_silver + nb_seed_silver_fuel, lh_bronze + nb_seed_bronze_fuel (demo tenant) -> {ENV}-Shared-INGESTION-ENGINE
src/fabric/ingestion-writeback/ nb_writeback_bronze_to_sql, nb_d10_demo_driver, pl_writeback, pl_writeback_copy (+ parameter.yml) -> {ENV}-Shared-INGESTION-ENGINE
src/fabric/alternatives/     Direct Lake on SQL variant of the model expression (not deployed)
demos/D10/                   D10 demo pack: README (quick start), d10_prepare/preflight/reset.py, live T-SQL + Spark SQL, expected_output.md
tests/                       sql/wh_gold, sql/control_db, dax/parity.dax, security/, writeback/ (CHECK 9), run_smoke_tests.py, lint_kit.py
monitoring/                  kql/ (workspace monitoring), sql/ (control DB, writeback status)
.github/workflows/, azure-pipelines/   CI/CD (build once, DEV on push to main, QA after approval)
docs/                        RUNBOOK, ANSWERS, ARCHITECTURE, DEPLOYMENT, PLACEHOLDERS, WRITEBACK
```

## Demo-to-file map

| Demo | Files |
|---|---|
| D1 env & bootstrap | `config/environments.yml`, `deploy/bootstrap/bootstrap_fabric.py`, `config/resolved.example.json`, `src/fabric/report-data-standard/` |
| D2 control DB & dependencies | `src/control-db/**`, `src/control-db/seed/control_seed_fuel.sql`, `tests/sql/control_db/*`, `src/fabric/report-engine/nb_migrate_control_tables.Notebook` |
| D3 CDC-aware dims | `src/wh-gold/masterdata/**`, `src/wh-gold/etl/**`, `src/wh-gold/stg/**`, `src/wh-gold/Scripts/post/01_unknown_members.sql`, `src/fabric/demo-ingestion/nb_seed_silver_fuel.Notebook`, `tests/sql/wh_gold/t01,t02,t06` |
| D4 fact + DQ gate | `src/wh-gold/fuel/StoredProcedures/usp_load_fact_fuel_txn.sql`, `src/wh-gold/dq/**`, `tests/sql/wh_gold/t04,t05,t07,t08` |
| D5 odometer changed-key set | `src/wh-gold/fuel/StoredProcedures/usp_load_fact_asset_snapshot.sql`, `src/wh-gold/stg/Tables/asset_*.sql`, `tests/sql/wh_gold/t03` |
| D6 pipelines, blocking, metadata refresh | `src/fabric/report-engine/pl_gold_*.DataPipeline`, `nb_refresh_sql_endpoint.Notebook`, `src/control-db/ctl/StoredProcedures/*`, `src/control-db/seed/demo_fault_injection.sql`, `monitoring/sql/blocked_chains.sql` |
| D7 views + Direct Lake model + parity | `src/wh-gold/rpt_fuel/Views/*`, `src/fabric/report-bi-standard/sm_fuel.SemanticModel/**`, `tests/dax/parity.dax`, `tests/sql/wh_gold/t09` |
| D8 security as data | `src/wh-gold/sec/**`, `src/wh-gold/Scripts/post/03_rls.sql`, `04_ddm.sql`, `05_roles_and_grants.sql`, `src/wh-gold/seed/seed_security_demo.sql`, `.../roles/ClientScope.tmdl`, `tests/security/*`, `tests/sql/wh_gold/t10` |
| D9 Git → DEV → QA | `.github/workflows/*`, `azure-pipelines/**`, `deploy/**`, `src/fabric/*/parameter.yml`, `tests/run_smoke_tests.py`, `docs/DEPLOYMENT.md` |
| D10 writeback Bronze → SQL (check 9) | `demos/D10/*` (pack: prepare / preflight / reset, live queries, expected output), `src/fabric/ingestion-writeback/*` (`nb_writeback_bronze_to_sql`, `nb_d10_demo_driver`, `pl_writeback`, `pl_writeback_copy`), `src/fabric/demo-ingestion/nb_seed_bronze_fuel.Notebook`, `lh_bronze.Lakehouse`, `src/writeback-db/**`, `deploy/azure/*`, `deploy/cicd/set_writeback_schedule.py`, `tests/writeback/**`, `docs/WRITEBACK.md` |
| Monitoring | `monitoring/kql/*`, `monitoring/sql/*` (incl. `writeback_status.sql`) |

## Key design decisions (short)

1. **Dependencies are rows** (`ctl.entity_dependency`), waves computed in SQL; failure blocks all transitive downstream steps.
2. **One atomic unit per entity**; watermarks in the warehouse, **append-only** (Fabric detects write-write conflicts per table).
3. **CDC-aware Silver consumption**: latest post-image per key, pre-images ignored, soft deletes.
4. **refreshMetadata first** in every Gold run (SQL analytics endpoint sync is asynchronous).
5. **Logic once in Gold**; thin views (SQL tools) and thin measures (Direct Lake on OneLake over tables).
6. **Security once, as data**: `sec.user_client` drives warehouse RLS and model RLS; fixed-identity model connection.
7. **Git holds code**: DACPAC for SQL, fabric-cicd for items, placeholders + generated `parameter.yml`, connections per env.
8. **Writeback exactly once**: Bronze change data feed since a watermark kept in the target; MERGE + watermark in one transaction;
   row-hash idempotency and soft deletes; one dacpac for the Fabric SQL database (default) and Azure SQL Hyperscale.

## Validation status

Offline: `python tests/lint_kit.py` (Python compile, YAML/JSON parse, Fabric T-SQL guard, placeholder guard, cross-file consistency,
`bash -n`, writeback T-SQL structure and cross-references, Bicep structure, D10 pack structure), plus dry-runs and mocks of the D10 scripts. Not executed against a live tenant while authoring —
see the “validate on first import” notes in the model and pipelines, `docs/WRITEBACK.md` §10, and run the smoke tests in DEV first.
