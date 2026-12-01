# Writeback Bronze → SQL database (D10 · CHECK 9)

> Illustrative names and synthetic, fictitious data. Not validated on a tenant while authoring — see section 10.
> Default target: **SQL database in Fabric** `sqldb_writeback`. Option: **Azure SQL Database Hyperscale**. Same code, same dacpac.

**CHECK 9 — “A Bronze change lands in the SQL database exactly once.”**

## 1. What it does

```mermaid
flowchart LR
    subgraph ING["{ENV}-Shared-INGESTION-ENGINE"]
        B["lh_bronze.dbo.fuel_transaction<br/>Delta, change data feed ON<br/>(demo stand-in for the partner's Bronze)"]
        NB["nb_writeback_bronze_to_sql<br/>(pl_writeback, scheduled after Bronze lands)"]
        SQLF["sqldb_writeback<br/>SQL database in Fabric (default)"]
    end
    AZ["Azure SQL Database Hyperscale<br/>serverless (option)"]
    OP["SQL Server on premises<br/>(low-code option: pl_writeback_copy via gateway)"]
    B -- "1 watermark (Spark connector)<br/>2 readChangeFeed since watermark" --> NB
    NB -- "3 wb_stg (truncate + bulk insert)<br/>4 EXEC wb.usp_merge_fuel_transaction (JDBC)" --> SQLF
    NB -. "target_kind = azure_sql" .-> AZ
    B -. "change table + Copy activity" .-> OP
```

| Step | What | How |
|---|---|---|
| 1 | Read the watermark (last Bronze Delta version applied) and the entity row | Spark connector for SQL databases: `spark.read.option("url", url).option("query", …).mssql()` — Entra pass-through by default, `accesstoken` option for a service principal |
| 2 | Read the Bronze change data feed since the watermark | `readChangeFeed`, `startingVersion = watermark + 1`, `endingVersion = latest`; drop `update_preimage`; last change per `transaction_id`; `delete` → `is_deleted = 1` |
| 3 | Write staging `wb_stg.fuel_transaction` | `.mode("overwrite").option("truncate", True).option("reliabilityLevel", "NO_DUPLICATES").mssql(...)` |
| 4 | Apply in ONE transaction | `EXEC wb.usp_merge_fuel_transaction @run_id` over JDBC (`DriverManager` + Entra access token): MERGE (upsert + soft delete) → watermark = `MAX(_bronze_version)` → run log → COMMIT |
| — | No new Bronze version | exit with 0 changes (run logged `NoChange`, watermark untouched) |

Metadata-driven: `wb.writeback_entity` holds source table, key, staging table, target table, MERGE procedure and the
canonical hash columns. Adding an entity = one row + its staging/target tables + its MERGE procedure.

## 2. Why it is exactly once

| Risk | Guard |
|---|---|
| Run fails after staging, before or during the MERGE | MERGE and watermark commit **together**; any error rolls both back (`XACT_ABORT ON`, `TRY/CATCH`, `ROLLBACK`, `THROW`). The next run re-reads the same Bronze versions. |
| The same change is applied twice (retry, re-run, replayed staging) | The procedure ignores staged rows at or below the watermark, and updates a row only when `row_hash` or `is_deleted` changed. Re-applying = 0 rows. |
| Several changes to one key in the window | Last change per key (`ROW_NUMBER` over `_commit_version DESC`, insert/post-image wins over delete in the same version) — in Spark and again in SQL. |
| Out-of-order apply | An update is applied only if `s._bronze_version >= t._bronze_version`. |
| Executor restart duplicates staging rows | `reliabilityLevel = NO_DUPLICATES` + the per-key dedup in SQL. |
| Two runs at once | The procedure locks the entity's watermark row (`UPDLOCK, HOLDLOCK`) until COMMIT. |
| Commits land in Bronze during the run | Fixed window `endingVersion = latest` read at the start; later commits wait for the next run. |
| Deletes | Soft delete (`is_deleted = 1`, `deleted_at_utc`); never a physical delete — auditable, re-activatable. |

## 3. The notebook steps 1–4 (slide excerpt)

Condensed from `nb_writeback_bronze_to_sql` (which reads the same names from `wb.writeback_entity`, adds retries and logging):

```python
import com.microsoft.sqlserver.jdbc.spark                        # Spark connector for SQL databases (built in)
url = f"jdbc:sqlserver://{server}:1433;database={database};encrypt=true;"
# 1  watermark - Entra pass-through (the identity running the notebook)
wm = spark.read.option("url", url).option("query", "SELECT last_bronze_version FROM wb.writeback_watermark "
     "WHERE entity_name = 'fuel_transaction'").mssql().first()[0]
if spark.sql("DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction LIMIT 1").first()["version"] <= wm:
    notebookutils.notebook.exit("0 changes")                     # no new Bronze version
# 2  Bronze change data feed since the watermark: last change per key, delete -> is_deleted
last = Window.partitionBy("transaction_id").orderBy(F.desc("_commit_version"), F.desc("_change_type"))
chg = (spark.read.format("delta").option("readChangeFeed", "true").option("startingVersion", wm + 1)
       .table("lh_bronze.dbo.fuel_transaction").where("_change_type != 'update_preimage'")
       .withColumn("rn", F.row_number().over(last)).where("rn = 1")
       .withColumn("is_deleted", F.col("_change_type") == "delete"))
# 3  staging: truncate keeps table + grants; NO_DUPLICATES survives executor retries
(chg.select(stg_cols).write.mode("overwrite").option("truncate", True)
    .option("reliabilityLevel", "NO_DUPLICATES").option("url", url).mssql("wb_stg.fuel_transaction"))
# 4  MERGE + watermark in ONE SQL transaction: stored procedure over JDBC with an Entra token
props = spark._jvm.java.util.Properties()
props.setProperty("accessToken", notebookutils.credentials.getToken("https://database.windows.net/"))
conn = spark._jvm.java.sql.DriverManager.getConnection(url, props)
cs = conn.prepareCall("{call wb.usp_merge_fuel_transaction(?)}"); cs.setString(1, run_id); cs.execute(); conn.close()
```

`stg_cols` = the staging columns: the business columns, `is_deleted`, `_change_type`, `_commit_version AS _bronze_version`,
`_commit_timestamp AS _commit_ts`. For a service principal, add `.option("accesstoken", token)` to steps 1 and 3 and use the
same token in step 4 (the notebook's `auth = "service_principal"` reads the secrets from Key Vault).

## 4. The MERGE procedure (core lines)

`src/writeback-db/wb/StoredProcedures/usp_merge_fuel_transaction.sql` (condensed):

```sql
BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @from_version = last_bronze_version FROM wb.writeback_watermark WITH (UPDLOCK, HOLDLOCK)
   WHERE entity_name = 'fuel_transaction';
  -- #src = last change per key from wb_stg with _bronze_version > @from_version (pre-images ignored),
  --        row_hash = HASHBYTES('SHA2_256', CONCAT_WS('|', <canonical business columns>))
  MERGE wb.fuel_transaction WITH (HOLDLOCK) AS t
  USING #src AS s ON t.transaction_id = s.transaction_id
  WHEN MATCHED AND s._bronze_version >= t._bronze_version
               AND (t.row_hash <> s.row_hash OR t.is_deleted <> s.is_deleted) THEN
       UPDATE SET /* business columns */ ..., t.is_deleted = s.is_deleted,
              t.deleted_at_utc = CASE WHEN s.is_deleted = 1 THEN COALESCE(s._commit_ts, SYSUTCDATETIME()) END,
              t._bronze_version = s._bronze_version, t._loaded_at_utc = SYSUTCDATETIME(), t.row_hash = s.row_hash, t._run_id = @run_id
  WHEN NOT MATCHED BY TARGET AND s.is_deleted = 0 THEN
       INSERT (...) VALUES (...)
  OUTPUT $action, deleted.is_deleted, inserted.is_deleted INTO @actions;      -- inserted / updated / soft-deleted counts
  UPDATE wb.writeback_watermark SET last_bronze_version = @to_version, last_run_id = @run_id   -- @to_version = MAX(_bronze_version) of #src
   WHERE entity_name = 'fuel_transaction' AND @to_version > @from_version;
  IF @inject_failure = 1 THROW 52099, 'Injected failure after MERGE and watermark update, before COMMIT', 1;
  INSERT wb.writeback_run (..., status, rows_inserted, rows_updated, rows_deleted, ...) VALUES (..., 'Succeeded', @ins, @upd, @del, ...);
  COMMIT TRANSACTION;
END TRY
BEGIN CATCH
  IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;                                    -- MERGE and watermark undone together
  INSERT wb.writeback_run (..., status, message) VALUES (..., 'Failed', ERROR_MESSAGE());
  THROW;
END CATCH
```

## 5. Expected results (CHECK 9)

| Step | Bronze | Writeback result |
|---|---|---|
| start | batch 1: 50,000 rows (version 1), CDF on | target empty, watermark −1 (“run 0 not yet executed”) |
| **(a)** run 1 | — | **50,000 inserted**, 0 updated, 0 soft-deleted; watermark 1 |
| mutate | +30 new (`BT-0050001..030`), 120 amounts +1.00, 15 deleted (versions 2–4) | CDF: 30 insert, 120 + 120 update pre/post-images, 15 delete |
| **(d)** run with `inject_failure = True` | — | notebook **fails**; run log `Failed`; 0 rows with that run id; **watermark still 1** |
| **(b)** run 2 | — | **30 inserted, 120 updated, 15 soft-deleted** (165 rows stamped); watermark 4 — the failed attempt is caught up |
| **(c)** run 3 | no new version | **0 changes** (`NoChange`), watermark 4 |
| **(e)** parity | 50,015 rows | **50,015 active** rows (+15 soft-deleted = 50,030 keys, each once); `SUM(amount)` and row-hash checksum = Bronze; `wb.v_writeback_status.parity_ok = 1` |

Run it: `python tests/writeback/run_writeback_check.py --env DEV` (full sequence) or `--assert-only --run-prefix D10` after the
live demo. Details: `tests/writeback/README.md`.

## 6. Two targets, one code path

| | SQL database in Fabric (default) | Azure SQL Database Hyperscale (option) |
|---|---|---|
| Where | `sqldb_writeback` in `{ENV}-Shared-INGESTION-ENGINE` | logical server + `sqldb_writeback` (`deploy/azure/writeback_hyperscale.bicep`) |
| Created by | `bootstrap_fabric.py` (item shell) | `deploy/azure/deploy_writeback_hyperscale.sh` (az CLI + Bicep) |
| Schema | `src/writeback-db` dacpac (target platform: SQL database in Fabric) | **the same dacpac**, published with `/p:AllowIncompatiblePlatform=True` |
| Config | `writeback.target_kind: fabric_sqldb`, `server/database: auto` | `target_kind: azure_sql`, `server: <name>.database.windows.net`, `database: sqldb_writeback` |
| Auth | Microsoft Entra only (Fabric) | **Entra-only authentication**, admin = Entra group (`entra_admin_group_*`) |
| Network | inside Fabric | demo: public endpoint + “Allow Azure services”; production: private endpoint + Fabric **managed private endpoint**, public access off |
| Notebook identity needs | Fabric item access (workspace role) — plus the explicit user from the grant script | a database user: `CREATE USER [<INGESTION-ENGINE>] FROM EXTERNAL PROVIDER` + `db_datareader`, `db_datawriter`, `EXECUTE ON SCHEMA::wb` (+ `ALTER ON SCHEMA::wb_stg` for the truncate) |

The T-SQL stays inside the subset shared by SQL database in Fabric, Azure SQL Database and SQL Server 2017+
(`CONCAT_WS`, `DATEDIFF_BIG`, `HASHBYTES('SHA2_256')`, `MERGE … OUTPUT`), so the low-code path can reuse it on premises.

### Hyperscale serverless and auto-pause (checked on Microsoft Learn)

- Serverless is available in General Purpose **and Hyperscale**; **auto-pause / auto-resume is GA in General Purpose and a
  PREVIEW feature in Hyperscale**. For Hyperscale (preview) the default and **minimum auto-pause delay is 60 minutes**; databases
  created through CLI, PowerShell or REST without an explicit delay get 60 minutes; `-1` disables auto-pause; named replicas
  are not supported with auto-pause in the preview.
  Source: https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-auto-pause-resume
  (overview: https://learn.microsoft.com/azure/azure-sql/database/serverless-tier-overview)
- Kit setting: `HS_S_Gen5`, max 2 vCores, min 0.5, **`autoPauseDelay = -1` (off) set explicitly** — no preview dependency and no
  resume delay during the live demo. To save cost later, set `auto_pause_delay_minutes: 60` (or more) and accept the preview and
  a first-connection error 40613 while the database resumes (the notebook retries transient errors 40613/40197/40501…).

## 7. Identities and permissions

| Who runs the notebook | SQL database in Fabric | Azure SQL Hyperscale |
|---|---|---|
| Presenter, interactively | workspace Admin/Member/Contributor → access through Fabric permissions | must be a database user: member of the Entra admin group, or `writeback.extra_principal_name` |
| `pl_writeback`, Notebook activity connection = **workspace identity** (recommended) | INGESTION-ENGINE identity is Contributor on its workspace (role matrix) + explicit user | user created by `grant_writeback_identity.sql` |
| `pl_writeback` without a connection | the identity the pipeline runs as (assumed: the last publisher, i.e. the deployment SP after fabric-cicd) | that identity must be a database user |
| `deploy_sql.*` in CI (service principal) | SP is workspace Admin; user created `WITH SID = <application id>, TYPE = E` | SP member of the Entra admin group; same `WITH SID` form (no Directory Readers needed) |

`grant_writeback_identity.sql` uses `CREATE USER [...] FROM EXTERNAL PROVIDER` when you are signed in as a user and the
`WITH SID` form when you are signed in as a service principal (a service principal cannot resolve names in Entra without
Directory Readers). On SQL database in Fabric, Microsoft Learn states that `FROM EXTERNAL PROVIDER` requires the signed-in
user to be in the Entra **Directory Readers** role; if that is refused, run `WB_CREATE_USER_MODE=sid bash deploy/sql/deploy_sql.sh <ENV> --target sqldb_writeback`
(the `WITH SID` form needs only the application id that bootstrap records). `ALTER ON SCHEMA::wb_stg` is needed because the
connector's `truncate` option issues `TRUNCATE TABLE`.

## 8. Low-code alternative for an on-premises SQL Server

`pl_writeback_copy` (template): **Copy activity** from `lh_bronze.dbo.fuel_transaction_changes` to `wb_stg.fuel_transaction`
through an **on-premises data gateway** connection (pre-copy `TRUNCATE`), then a **Stored procedure activity** calling the
**same** `wb.usp_merge_fuel_transaction`.

- A Copy activity cannot read the Delta change data feed (its Lakehouse source offers a table, time travel by version/timestamp,
  or a T-SQL query through the SQL analytics endpoint). The demo seed therefore also materialises the change rows as
  `fuel_transaction_changes`; at Wheels the partner's Silver already lands every Bronze change (pre/post images, deletes) and
  can play that role. The MERGE procedure ignores rows at or below the watermark, so copying the whole change table is correct;
  for volume, switch the source to *T-SQL Query (preview)* with `WHERE _bronze_version > <watermark>`.
- **One Copy activity can use only one on-premises data gateway**; if both ends were on premises behind different gateways you
  would need two Copy activities with an intermediate cloud store
  (https://learn.microsoft.com/fabric/data-factory/copy-data-activity).
- **Copy job with Upsert (merge)** is the no-code option, but with a **watermark** source it **does not propagate deletes**
  — watermark-based incremental copy cannot detect deleted rows (https://learn.microsoft.com/fabric/data-factory/incremental-copy-job).
  Copy job in **CDC** mode does replicate deletes for supported source/destination pairs; the CDC connector list includes
  Fabric Lakehouse tables and on-premises SQL Server — check the exact source/destination support for your pair on
  https://learn.microsoft.com/fabric/data-factory/cdc-copy-job before relying on it.
- The SQL Server target needs SQL Server 2017+ for the shared T-SQL; publish the same dacpac with
  `/p:AllowIncompatiblePlatform=True`.
- Deployed only when `writeback.connections.onprem_sql_gateway` holds a real connection id (while it is the placeholder
  `<ENV_CONN_WB_ONPREM_SQL_ID>`, `deploy_items.py` excludes the pipeline).

## 9. Deploy and schedule

```bash
# default target: SQL database in Fabric
python deploy/bootstrap/bootstrap_fabric.py --env DEV                    # lh_bronze + sqldb_writeback shells, INGESTION-ENGINE identity
bash deploy/sql/deploy_sql.sh DEV --target sqldb_writeback                # dacpac + workspace identity user/grants
python deploy/cicd/deploy_items.py --env DEV --include-demo               # nb_seed_bronze_fuel + lh_bronze, nb_writeback_*, pl_writeback(_copy)
python deploy/cicd/set_writeback_schedule.py --env DEV                    # pl_writeback schedule, DISABLED
# option: Azure SQL Hyperscale (set writeback.target_kind: azure_sql + azure_sql block first)
bash deploy/azure/deploy_writeback_hyperscale.sh DEV --what-if
bash deploy/azure/deploy_writeback_hyperscale.sh DEV --with-schema
```

CI (`.github/workflows`, `azure-pipelines`) builds `sqldb_writeback.dacpac` with the other dacpacs and publishes it to the
configured target of each environment; the smoke tests run `--writeback` (objects ready + parity).

“Run after Bronze lands”: a schedule (`schedule_interval_minutes`) is the simple option; the event-shaped option is an
*Invoke pipeline* activity at the end of the Bronze ingestion pipeline. Both are safe to overlap because of the watermark lock.

### Demo pack (D10)

`demos/D10/` makes the demo repeatable with one command per step (quick start: `demos/D10/README.md`):

| Command | What it does |
|---|---|
| `python demos/D10/d10_prepare.py --env DEV [--target azure_sql] [--dry-run] [--yes]` | bootstrap → (hyperscale) → params → dacpac → grants → items → seed `reset` + `1` (Fabric Job Scheduler, waits) → `reset_writeback_demo.sql` → schedule disabled → preflight. Idempotent; `--skip-<step>`, `--from <step>`, `--no-build`, `--shell pwsh` |
| `python demos/D10/d10_preflight.py --env DEV [--offline] [--json]` | GREEN/RED: config (no placeholder in the required writeback settings, parameter files in sync), items deployed, `pl_writeback` schedule disabled, Bronze table + CDF + version 1 + 50,000 rows, writeback objects + entity row + watermark -1 + 0 rows, identity user + grants. Exit 1 on any RED |
| `python demos/D10/d10_reset.py --env DEV --yes` | seed `reset` → seed `1` → `reset_writeback_demo.sql` → preflight (rehearsals, after the session) |
| `demos/D10/d10_live_queries.sql`, `demos/D10/d10_bronze_checks.sql` | the live T-SQL (`-- STEP 2…8`) and Spark SQL (steps 1 and 4) |
| `nb_d10_demo_driver` (INGESTION-ENGINE) | one-click fallback: `notebookutils.notebook.run` of R1 → mutate → FAIL (caught) → R2 → R3 with run ids `D10-R1/-FAIL/-R2/-R3`, prints exit JSON + watermark + counts per step and a PASS/FAIL summary |
| `demos/D10/expected_output.md` | the exact expected output of every step, for narrating |

The preflight reads the Bronze Delta log over the OneLake DFS endpoint without Spark: the latest commit gives the version,
`metaData` gives the CDF flag, and the `add`/`remove` statistics give the row count. If the statistics are missing or a
checkpoint exists, it falls back to the lakehouse SQL analytics endpoint (refreshMetadata, then `COUNT_BIG(*)`).

## 10. Not validated on a tenant (be explicit when presenting)

- Nothing here ran against Fabric or Azure while authoring: no dacpac build, no SqlPackage publish (incl. the
  `AllowIncompatiblePlatform` publish to Azure SQL), no Bicep build/what-if, no notebook or pipeline run.
- `notebookutils.credentials.getToken("https://database.windows.net/")`: the documented audience keys are `storage`, `pbi`,
  `keyvault`, `kusto`; the SQL audience is widely used but not in that list. Fallback: `auth = "service_principal"`.
- Spark connector behaviour to confirm: strict schema check with the staging table (the notebook aligns types/nullability),
  `NO_DUPLICATES` together with `overwrite` + `truncate`, Entra pass-through to Azure SQL.
- Row-hash parity relies on byte-identical canonical strings in Spark and SQL (decimal scale, UTC epoch microseconds).
- Pipeline JSON (Notebook activity parameters, Copy activity Lakehouse source / SQL Server sink / gateway connection shape):
  validate on first import and re-save in the designer; the Notebook activity **workspace identity connection** is set in the UI.
- Hyperscale serverless minimum vCores for a 2-vCore maximum (0.5 assumed) and the `HS_S_Gen5` SKU name in your region
  (`az sql db list-editions -l <region> -o table`).
- The identity a pipeline-run notebook uses when no connection is set (assumed: the last publisher).
- D10 pack (offline-checked only: dry-runs and mocks with fake Fabric/OneLake/SQL responses):
  - OneLake DFS list/read parameters used by the preflight (`resource=filesystem`, `directory=<lakehouseId>/Tables/dbo/...`) and the shape of the job-instance response (`status`, `failureReason`);
  - `notebookutils.notebook.run` behaviour in the driver: the child's failure surfaces as an exception in the parent, and children use the parent's default lakehouse/session;
  - the offline-computed sums, checksums and sample rows in `demos/D10/expected_output.md` (counts are exact by construction). Confirm them in the QA rehearsal.
