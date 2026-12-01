# Fabric notebook source

# METADATA ********************

# META {
# META   "kernel_info": {
# META     "name": "synapse_pyspark"
# META   },
# META   "dependencies": {
# META     "lakehouse": {
# META       "default_lakehouse": "5ca1ab1e-0000-4000-8000-00000000a003",
# META       "default_lakehouse_name": "lh_bronze",
# META       "default_lakehouse_workspace_id": "5ca1ab1e-0000-4000-8000-00000000a001"
# META     }
# META   }
# META }

# MARKDOWN ********************

# # nb_writeback_bronze_to_sql - writeback Bronze -> SQL database (illustrative, synthetic data)
# 
# One code path, two targets: **SQL database in Fabric** `sqldb_writeback` (default, `target_kind = fabric_sqldb`)
# or **Azure SQL Database Hyperscale** (`target_kind = azure_sql`). Metadata-driven: the entity row in
# `wb.writeback_entity` names the Bronze table, key, staging table and MERGE procedure.
# 
# | step | what | how |
# |---|---|---|
# | 1 | read config + watermark | Spark connector for SQL databases, `.option("query", ...).mssql()`, Entra pass-through |
# | 2 | read the Bronze change data feed since the watermark | `readChangeFeed`, `startingVersion = watermark + 1`; last change per key; `update_preimage` dropped; delete -> `is_deleted = 1` |
# | 3 | write staging | `.mode("overwrite").option("truncate", True).option("reliabilityLevel", "NO_DUPLICATES").mssql("wb_stg.fuel_transaction")` |
# | 4 | MERGE + watermark in ONE SQL transaction | `EXEC wb.usp_merge_fuel_transaction` over JDBC (`DriverManager` + Entra access token) |
# 
# No new Bronze version -> exit with 0 changes (run logged as `NoChange`). A failure anywhere before COMMIT leaves the
# watermark unchanged, so the next run catches up: **a Bronze change lands in the SQL database exactly once** (CHECK 9).
# 
# Validate in DEV: the SQL token audience used in step 4 is not in the documented `getToken` audience-key list.

# PARAMETERS CELL ********************

target_kind = "fabric_sqldb"        # fabric_sqldb (default) | azure_sql
server = "auto"                     # auto = sqldb_writeback in this workspace (fabric_sqldb only) | <host>, no port
database = "auto"                   # auto (fabric_sqldb only) | database name
entity = "fuel_transaction"         # row in wb.writeback_entity
inject_failure = False              # True = the MERGE procedure throws after MERGE + watermark, before COMMIT (CHECK 9d)
run_id = ""                         # pl_writeback passes @pipeline().RunId; empty = generated
auth = "passthrough"                # passthrough = Entra identity running the notebook | service_principal
sp_key_vault_url = ""               # service_principal only: Key Vault holding the three secrets below (no secrets in code)
sp_tenant_id_secret = "wb-sp-tenant-id"
sp_client_id_secret = "wb-sp-client-id"
sp_client_secret_secret = "wb-sp-client-secret"
fabric_sqldb_item = "sqldb_writeback"

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

import json
import re
import time
import uuid

import requests
import com.microsoft.sqlserver.jdbc.spark  # noqa: F401  Spark connector for SQL databases (preinstalled in the Fabric runtime)
from pyspark.sql import functions as F
from pyspark.sql.types import TimestampType
from pyspark.sql.window import Window

import notebookutils

spark.conf.set("spark.sql.session.timeZone", "UTC")   # row_hash parity: timestamps are compared as UTC epoch microseconds

inject_failure = str(inject_failure).strip().lower() in ("true", "1", "yes")
run_id = (run_id or "").strip() or f"WB-{time.strftime('%Y%m%d-%H%M%S', time.gmtime())}-{uuid.uuid4().hex[:8]}"
IDENT = re.compile(r"^[A-Za-z0-9_]+$")
QUALIFIED = re.compile(r"^[A-Za-z0-9_]+\.[A-Za-z0-9_]+$")
if not IDENT.match(entity):
    raise ValueError(f"entity must be an identifier, got {entity!r}")
if target_kind not in ("fabric_sqldb", "azure_sql"):
    raise ValueError(f"target_kind must be fabric_sqldb or azure_sql, got {target_kind!r}")
if auth not in ("passthrough", "service_principal"):
    raise ValueError(f"auth must be passthrough or service_principal, got {auth!r}")
DB_SCOPE = "https://database.windows.net/.default"


def resolve_fabric_sqldb(item_name: str) -> tuple:
    """server/database of a SQL database item in THIS workspace (Fabric REST, token of the running identity)."""
    ws_id = notebookutils.runtime.context.get("currentWorkspaceId")
    headers = {"Authorization": f"Bearer {notebookutils.credentials.getToken('pbi')}"}
    r = requests.get(f"https://api.fabric.microsoft.com/v1/workspaces/{ws_id}/sqlDatabases", headers=headers, timeout=60)
    r.raise_for_status()
    db = next((d for d in r.json().get("value", []) if d.get("displayName") == item_name), None)
    if db is None:
        raise RuntimeError(f"SQL database {item_name} not found in workspace {ws_id} - run bootstrap or set server/database")
    props = db.get("properties") or {}
    return props["serverFqdn"], props["databaseName"]


if server == "auto" or database == "auto":
    if target_kind != "fabric_sqldb":
        raise ValueError("server/database 'auto' only works with target_kind = fabric_sqldb")
    server, database = resolve_fabric_sqldb(fabric_sqldb_item)
server = server.replace("tcp:", "").split(",")[0].strip()
if target_kind == "azure_sql" and not server.endswith(".database.windows.net"):
    print(f"WARNING target_kind=azure_sql but server {server} is not *.database.windows.net")
url = f"jdbc:sqlserver://{server}:1433;database={database};encrypt=true;trustServerCertificate=false;loginTimeout=60;"
print(f"run_id={run_id} target_kind={target_kind} server={server} database={database} auth={auth}")


def sp_token() -> str:
    """Service principal token for the SQL database scope; secrets come from Key Vault at run time."""
    from azure.identity import ClientSecretCredential

    def secret(name):
        return notebookutils.credentials.getSecret(sp_key_vault_url, name)

    cred = ClientSecretCredential(secret(sp_tenant_id_secret), secret(sp_client_id_secret), secret(sp_client_secret_secret))
    return cred.get_token(DB_SCOPE).token


def sql_token() -> str:
    """Access token for the JDBC call of step 4: the service principal, or the identity running the notebook."""
    if auth == "service_principal":
        return sp_token()
    # Validate in DEV: the database audience is not in the documented audience-key list (storage, pbi, keyvault, kusto).
    return notebookutils.credentials.getToken("https://database.windows.net/")


def sql_opts() -> dict:
    """Spark connector options: Entra pass-through by default; an access token for a service principal."""
    opts = {"url": url}
    if auth == "service_principal":
        opts["accesstoken"] = sp_token()
    return opts


TRANSIENT = ("40613", "40197", "40501", "49918", "49919", "49920", "10928", "10929")


def retry(fn, attempts: int = 4, wait_s: int = 20):
    """Retries transient SQL errors only - e.g. 40613 while a serverless database resumes after an auto-pause."""
    for i in range(attempts):
        try:
            return fn()
        except Exception as exc:  # noqa: BLE001
            if i == attempts - 1 or not any(code in str(exc) for code in TRANSIENT):
                raise
            print(f"transient SQL error ({str(exc)[:120]}...), retry {i + 1}/{attempts - 1} in {wait_s}s")
            time.sleep(wait_s)


def sql_query(query: str):
    return retry(lambda: spark.read.options(**sql_opts()).option("query", query).mssql())


JDBC_NULL = {"string": 12, "long": -5, "bool": -7, "decimal": 3}   # java.sql.Types


def call_proc(call: str, binds: list) -> dict:
    """EXEC a stored procedure over plain JDBC (DriverManager + Entra access token); returns the first result row."""
    def run():
        props = spark._jvm.java.util.Properties()
        props.setProperty("accessToken", sql_token())
        conn = spark._jvm.java.sql.DriverManager.getConnection(url, props)
        try:
            cs = conn.prepareCall(call)
            for i, (kind, value) in enumerate(binds, start=1):
                if value is None:
                    cs.setNull(i, JDBC_NULL[kind])
                elif kind == "string":
                    cs.setString(i, str(value))
                elif kind == "long":
                    cs.setLong(i, int(value))
                elif kind == "bool":
                    cs.setBoolean(i, bool(value))
                elif kind == "decimal":
                    cs.setBigDecimal(i, spark._jvm.java.math.BigDecimal(str(value)))
            has_rs = cs.execute()
            while not has_rs and cs.getUpdateCount() != -1:
                has_rs = cs.getMoreResults()
            row = {}
            if has_rs:
                rs = cs.getResultSet()
                md = rs.getMetaData()
                if rs.next():
                    row = {md.getColumnLabel(c): rs.getString(c) for c in range(1, md.getColumnCount() + 1)}
            return row
        finally:
            conn.close()
    return retry(run)


def hash4(df, cols: list):
    """First 4 bytes of SHA2_256 over the canonical row as an unsigned int - the same canonical form as the
    row_hash computed by the MERGE procedure (timestamps as UTC epoch microseconds, NULL -> '')."""
    parts = []
    for c in cols:
        if isinstance(df.schema[c].dataType, TimestampType):
            v = F.expr(f"CAST(unix_micros(`{c}`) AS STRING)")
        else:
            v = F.col(c).cast("string")
        parts.append(F.coalesce(v, F.lit("")))
    return F.conv(F.substring(F.sha2(F.concat_ws("|", *parts), 256), 1, 8), 16, 10).cast("bigint")


def bronze_totals(src: str, version: int, cols: list, amount_col: str) -> tuple:
    """Control totals of the Bronze snapshot at a Delta version (time travel)."""
    snap = spark.sql(f"SELECT * FROM {src} VERSION AS OF {int(version)}")
    r = snap.agg(F.count(F.lit(1)).alias("n"), F.sum(amount_col).alias("amt"), F.sum(hash4(snap, cols)).alias("chk")).first()
    return int(r["n"]), (r["amt"] if r["amt"] is not None else 0), int(r["chk"] or 0)


def record_totals(version: int) -> dict:
    n, amt, chk = bronze_totals(src, version, hash_cols, amount_col)
    call_proc("{call wb.usp_record_source_totals(?, ?, ?, ?, ?, ?)}",
              [("string", run_id), ("string", entity), ("long", version), ("long", n), ("decimal", amt), ("long", chk)])
    return {"bronze_version": version, "bronze_active_rows": n, "bronze_sum_amount": str(amt), "bronze_hash_checksum": chk}

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

result = {"run_id": run_id, "entity": entity, "target_kind": target_kind, "server": server, "database": database}

# ---- 1) entity config + watermark: Spark connector for SQL databases (Entra pass-through) -------------------
cfg = sql_query(f"""
    SELECT e.source_table, e.key_columns, e.staging_table, e.merge_proc, e.hash_columns, e.amount_column,
           w.last_bronze_version
    FROM wb.writeback_entity AS e
    JOIN wb.writeback_watermark AS w ON w.entity_name = e.entity_name
    WHERE e.entity_name = '{entity}' AND e.is_active = 1""").first()
if cfg is None:
    raise RuntimeError(f"No active entity {entity} with a watermark row in wb.writeback_entity / wb.writeback_watermark")
src, stg_table, proc, amount_col = cfg["source_table"], cfg["staging_table"], cfg["merge_proc"], cfg["amount_column"]
keys = [k.strip() for k in cfg["key_columns"].split(",")]
hash_cols = [c.strip() for c in cfg["hash_columns"].split(",")]
if not (QUALIFIED.match(stg_table) and QUALIFIED.match(proc)):
    raise ValueError("staging_table and merge_proc must be schema.name")
wm = int(cfg["last_bronze_version"])
latest = int(spark.sql(f"DESCRIBE HISTORY {src} LIMIT 1").first()["version"])
result.update(watermark_before=wm, bronze_latest_version=latest)
print(f"watermark={wm}  latest Bronze version={latest}")

staged = 0
if latest > wm:
    try:
        # ---- 2) Bronze change data feed since the watermark: last change per key, delete -> is_deleted ----------
        last_change = Window.partitionBy(*keys).orderBy(F.desc("_commit_version"), F.desc("_change_type"))
        changes = (spark.read.format("delta")
                   .option("readChangeFeed", "true")
                   .option("startingVersion", wm + 1)
                   .option("endingVersion", latest)          # fixed window: commits landing meanwhile wait for the next run
                   .table(src)
                   .where("_change_type != 'update_preimage'")
                   .withColumn("_rn", F.row_number().over(last_change))   # same version: insert/postimage beat delete
                   .where("_rn = 1")
                   .withColumn("is_deleted", F.col("_change_type") == "delete")
                   .withColumnRenamed("_commit_version", "_bronze_version")
                   .withColumnRenamed("_commit_timestamp", "_commit_ts"))

        # shape = the staging table (column order, types; nullable like the staging columns) for the strict schema check
        stg_fields = sql_query(f"SELECT TOP 0 * FROM {stg_table}").schema.fields
        stg = changes.select([F.when(F.lit(True), F.col(f.name).cast(f.dataType)).alias(f.name) for f in stg_fields]).cache()
        staged = stg.count()

        # ---- 3) staging: truncate keeps the table, indexes and grants; NO_DUPLICATES survives executor retries --
        if staged:
            retry(lambda: stg.write.mode("overwrite")
                  .option("truncate", True)
                  .option("reliabilityLevel", "NO_DUPLICATES")
                  .options(**sql_opts())
                  .mssql(stg_table))
    except Exception as exc:
        try:   # best effort: Spark-side failure before the MERGE (the watermark was never touched)
            call_proc("{call wb.usp_log_writeback_run(?, ?, ?, ?, ?)}",
                      [("string", run_id), ("string", entity), ("string", "Failed"), ("long", wm), ("string", str(exc)[:3900])])
        except Exception as log_exc:  # noqa: BLE001
            print(f"could not log the failure in wb.writeback_run: {log_exc}")
        raise

if staged == 0:
    # no new Bronze version (or only commits without row changes, e.g. OPTIMIZE): 0 changes, watermark untouched
    reason = (f"no new Bronze version (latest {latest})" if latest <= wm
              else f"no row changes between Bronze versions {wm + 1} and {latest}")
    call_proc("{call wb.usp_log_writeback_run(?, ?, ?, ?, ?)}",
              [("string", run_id), ("string", entity), ("string", "NoChange"), ("long", wm), ("string", reason)])
    result.update(status="NoChange", rows_staged=0, rows_inserted=0, rows_updated=0, rows_deleted=0, watermark_after=wm)
else:
    # ---- 4) MERGE + watermark in ONE SQL transaction (stored procedure over JDBC + Entra access token) -----------
    try:
        merged = call_proc(f"{{call {proc}(?, ?)}}", [("string", run_id), ("bool", inject_failure)])
    except Exception:
        print("MERGE failed and was rolled back by the procedure: target rows AND watermark unchanged "
              f"(still {wm}). The next run re-reads the same Bronze versions.")
        raise
    result.update(status=merged.get("status"),
                  rows_staged=int(merged.get("rows_staged") or 0),
                  rows_inserted=int(merged.get("rows_inserted") or 0),
                  rows_updated=int(merged.get("rows_updated") or 0),
                  rows_deleted=int(merged.get("rows_deleted") or 0),
                  rows_unchanged=int(merged.get("rows_unchanged") or 0),
                  watermark_after=int(merged.get("to_version") or wm))

# control totals of the Bronze snapshot this run synchronised to (parity check, CHECK 9e)
result.update(record_totals(latest))
print(json.dumps(result, indent=2, default=str))

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

notebookutils.notebook.exit(json.dumps(result, default=str))

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }
