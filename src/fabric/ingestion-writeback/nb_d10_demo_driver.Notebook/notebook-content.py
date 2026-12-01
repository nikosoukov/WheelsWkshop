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

# # nb_d10_demo_driver - D10 fallback, one click (illustrative, synthetic data)
# 
# Runs the whole D10 sequence with `notebookutils.notebook.run` and checks every step against the expected results
# (`demos/D10/expected_output.md`):
# 
# | step | child notebook | run_id | expected |
# |---|---|---|---|
# | R1 | `nb_writeback_bronze_to_sql` | `D10-R1` | Succeeded, 50,000 inserted, watermark 1 |
# | mutate | `nb_seed_bronze_fuel` batch=`mutate` | - | CDF 30 insert, 120 + 120 update images, 15 delete; Bronze 50,015 rows, version 4 |
# | FAIL | `nb_writeback_bronze_to_sql` `inject_failure=True` | `D10-FAIL` | child fails (caught here), run log Failed, watermark still 1, 0 rows with that run id |
# | R2 | `nb_writeback_bronze_to_sql` | `D10-R2` | 30 inserted, 120 updated, 15 soft-deleted, watermark 4 |
# | R3 | `nb_writeback_bronze_to_sql` | `D10-R3` | NoChange, 0 changes, watermark 4 |
# | parity | `wb.v_writeback_status` | - | parity_ok = 1, 50,015 active + 15 soft-deleted |
# 
# Start state required: Bronze batch 1 only (version 1), target empty, watermark -1 (`demos/D10/d10_reset.py`), or set
# `reset_first = True` to do that reset here. The same run ids as the live demo are used, so
# `python tests/writeback/run_writeback_check.py --env <ENV> --assert-only --run-prefix D10` works afterwards.

# PARAMETERS CELL ********************

target_kind = "wb-target-kind-placeholder"     # replaced per environment by parameter.yml: fabric_sqldb | azure_sql
server = "wb-sql-server-placeholder"           # replaced: 'auto' (sqldb_writeback in this workspace) or <host>
database = "wb-sql-database-placeholder"       # replaced: 'auto' or database name
reset_first = False                            # True = Bronze reset + batch 1 + target reset before the sequence
fail_on_mismatch = True                        # raise at the end if any step differs from the expected results
timeout_seconds = 1800
run_prefix = "D10"
writeback_notebook = "nb_writeback_bronze_to_sql"
seed_notebook = "nb_seed_bronze_fuel"
bronze_table = "lh_bronze.dbo.fuel_transaction"
fabric_sqldb_item = "sqldb_writeback"

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

import json
import time

import requests
import com.microsoft.sqlserver.jdbc.spark  # noqa: F401  Spark connector for SQL databases (preinstalled)

import notebookutils


def _default(value, fallback):
    v = str(value if value is not None else "").strip()
    return fallback if (not v or v.startswith("wb-")) else v   # un-replaced Git placeholders -> defaults


def _flag(value) -> bool:
    return str(value).strip().lower() in ("true", "1", "yes")


target_kind = _default(target_kind, "fabric_sqldb")
server = _default(server, "auto")
database = _default(database, "auto")
reset_first = _flag(reset_first)
fail_on_mismatch = _flag(fail_on_mismatch)
timeout_seconds = int(timeout_seconds)


def resolve_fabric_sqldb(item_name: str) -> tuple:
    ws_id = notebookutils.runtime.context.get("currentWorkspaceId")
    headers = {"Authorization": f"Bearer {notebookutils.credentials.getToken('pbi')}"}
    r = requests.get(f"https://api.fabric.microsoft.com/v1/workspaces/{ws_id}/sqlDatabases", headers=headers, timeout=60)
    r.raise_for_status()
    db = next((d for d in r.json().get("value", []) if d.get("displayName") == item_name), None)
    if db is None:
        raise RuntimeError(f"SQL database {item_name} not found in this workspace")
    return db["properties"]["serverFqdn"], db["properties"]["databaseName"]


if server == "auto" or database == "auto":
    if target_kind != "fabric_sqldb":
        raise ValueError("server/database 'auto' only works with target_kind = fabric_sqldb")
    server, database = resolve_fabric_sqldb(fabric_sqldb_item)
server = server.replace("tcp:", "").split(",")[0].strip()
url = f"jdbc:sqlserver://{server}:1433;database={database};encrypt=true;trustServerCertificate=false;loginTimeout=60;"
CHILD_ARGS = {"target_kind": target_kind, "server": server, "database": database}
print(f"D10 driver: target_kind={target_kind} server={server} database={database} run_prefix={run_prefix}")

RESET_STATEMENTS = [   # the statements of src/writeback-db/seed/reset_writeback_demo.sql
    "TRUNCATE TABLE wb.fuel_transaction",
    "TRUNCATE TABLE wb_stg.fuel_transaction",
    "DELETE FROM wb.writeback_run",
    "UPDATE wb.writeback_watermark SET last_bronze_version = -1, last_run_id = NULL, updated_at_utc = SYSUTCDATETIME() "
    "WHERE entity_name = 'fuel_transaction'",
]


def query(sql: str):
    """Spark connector for SQL databases, Entra pass-through (the identity running this notebook)."""
    return spark.read.option("url", url).option("query", sql).mssql()


def exec_sql(statements: list) -> None:
    """Plain JDBC with an Entra token (only used by reset_first). Validate the token audience in DEV."""
    props = spark._jvm.java.util.Properties()
    props.setProperty("accessToken", notebookutils.credentials.getToken("https://database.windows.net/"))
    conn = spark._jvm.java.sql.DriverManager.getConnection(url, props)
    try:
        stmt = conn.createStatement()
        for s in statements:
            stmt.execute(s)
    finally:
        conn.close()


def state(run_id: str = "") -> dict:
    """Watermark and counts of the target (+ rows / run-log status of one run id)."""
    return query(f"""
        SELECT (SELECT last_bronze_version FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction') AS watermark,
               (SELECT COUNT_BIG(*) FROM wb.fuel_transaction)                         AS total_rows,
               (SELECT COUNT_BIG(*) FROM wb.fuel_transaction WHERE is_deleted = 0)    AS active_rows,
               (SELECT COUNT_BIG(*) FROM wb.fuel_transaction WHERE is_deleted = 1)    AS soft_deleted_rows,
               (SELECT COUNT_BIG(*) FROM wb.fuel_transaction WHERE _run_id = '{run_id}') AS rows_with_run_id,
               (SELECT TOP (1) status FROM wb.writeback_run WHERE run_id = '{run_id}' ORDER BY run_log_id DESC) AS run_log_status
        """).first().asDict()


def bronze_version() -> int:
    return int(spark.sql(f"DESCRIBE HISTORY {bronze_table} LIMIT 1").first()["version"])


def run_child(name: str, args: dict) -> dict:
    out = notebookutils.notebook.run(name, timeout_seconds, args)
    return json.loads(out) if out else {}


RESULTS = []


def check(step: str, expected: dict, actual: dict) -> bool:
    got = {k: actual.get(k) for k in expected}
    ok = all(got[k] == v for k, v in expected.items())
    RESULTS.append({"step": step, "result": "PASS" if ok else "FAIL", "expected": expected, "actual": got})
    print(f"{'PASS' if ok else 'FAIL'}  {step}\n      expected {expected}\n      actual   {got}")
    return ok


def show(step: str, exit_json: dict, st: dict) -> None:
    print(f"\n===== {step} =====")
    if exit_json:
        print("exit JSON:", json.dumps(exit_json, indent=2, default=str))
    print(f"watermark={st['watermark']}  total={st['total_rows']}  active={st['active_rows']}  "
          f"soft-deleted={st['soft_deleted_rows']}  rows with this run id={st['rows_with_run_id']}  "
          f"run log={st['run_log_status']}")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

# ---- start state: Bronze batch 1 only (version 1), target empty, watermark -1 --------------------------------
if reset_first:
    print("reset_first: Bronze reset + batch 1, then target reset")
    run_child(seed_notebook, {"batch": "reset"})
    run_child(seed_notebook, {"batch": "1"})
    exec_sql(RESET_STATEMENTS)

start = state()
start_version = bronze_version()
print(f"start: Bronze version={start_version}, watermark={start['watermark']}, target rows={start['total_rows']}")
if not (start_version == 1 and start["watermark"] == -1 and start["total_rows"] == 0):
    raise RuntimeError("Not in the D10 start state (Bronze version 1, watermark -1, empty target). Run "
                       "`python demos/D10/d10_reset.py --env <ENV>` or re-run this notebook with reset_first = True.")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

p = run_prefix

# R1 (a) - initial load
ex = run_child(writeback_notebook, {**CHILD_ARGS, "run_id": f"{p}-R1", "inject_failure": False})
st = state(f"{p}-R1")
show(f"{p}-R1", ex, st)
check("R1 (a) initial load", {"status": "Succeeded", "rows_inserted": 50000, "rows_updated": 0, "rows_deleted": 0,
                              "watermark": 1, "active_rows": 50000}, {**ex, **st})

# mutate - 30 new, 120 amounts +1.00, 15 deleted in Bronze (versions 2-4)
ex = run_child(seed_notebook, {"batch": "mutate"})
show("mutate (Bronze)", ex, state())
check("mutate Bronze CDF", {"version": 4, "rows": 50015,
                            "changes": {"insert": 30, "update_preimage": 120, "update_postimage": 120, "delete": 15}}, ex)

# FAIL (d) - injected failure after MERGE + watermark, before COMMIT: the child notebook fails ON PURPOSE
failed, err = False, ""
try:
    run_child(writeback_notebook, {**CHILD_ARGS, "run_id": f"{p}-FAIL", "inject_failure": True})
except Exception as exc:  # noqa: BLE001 - expected
    failed, err = True, str(exc)
st = state(f"{p}-FAIL")
show(f"{p}-FAIL", {}, st)
marker = "Injected failure" if "Injected failure" in err else ("52099" if "52099" in err else "(see child run)")
print(f"child notebook failed as expected: {failed}; error contains: {marker}")
check("FAIL (d) rolled back", {"notebook_failed": True, "run_log_status": "Failed", "watermark": 1,
                               "rows_with_run_id": 0, "active_rows": 50000}, {"notebook_failed": failed, **st})

# R2 (b) - catches up the failed attempt
ex = run_child(writeback_notebook, {**CHILD_ARGS, "run_id": f"{p}-R2", "inject_failure": False})
st = state(f"{p}-R2")
show(f"{p}-R2", ex, st)
check("R2 (b) mutations", {"status": "Succeeded", "rows_inserted": 30, "rows_updated": 120, "rows_deleted": 15,
                           "watermark": 4, "rows_with_run_id": 165, "active_rows": 50015, "soft_deleted_rows": 15},
      {**ex, **st})

# R3 (c) - nothing new in Bronze
ex = run_child(writeback_notebook, {**CHILD_ARGS, "run_id": f"{p}-R3", "inject_failure": False})
st = state(f"{p}-R3")
show(f"{p}-R3", ex, st)
check("R3 (c) no change", {"status": "NoChange", "rows_inserted": 0, "rows_updated": 0, "rows_deleted": 0,
                           "watermark": 4, "rows_with_run_id": 0}, {**ex, **st})

# parity (e) - target = Bronze snapshot (rows, SUM(amount), row-hash checksum)
par = query("""SELECT active_rows, deleted_rows, sum_amount, hash_checksum, src_bronze_version, src_active_rows,
                      src_sum_amount, src_hash_checksum, CAST(parity_ok AS int) AS parity_ok
               FROM wb.v_writeback_status WHERE entity_name = 'fuel_transaction'""").first().asDict()
print("\n===== parity =====\n", json.dumps(par, indent=2, default=str))
check("parity (e) target = Bronze", {"parity_ok": 1, "active_rows": 50015, "deleted_rows": 15}, par)

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

print("\n" + "=" * 100)
print(f"{'STEP':<30} {'RESULT':<7} EXPECTED")
print("-" * 100)
for r in RESULTS:
    print(f"{r['step']:<30} {r['result']:<7} {json.dumps(r['expected'], default=str)[:60]}")
failed_steps = [r["step"] for r in RESULTS if r["result"] != "PASS"]
print("-" * 100)
print(f"CHECK 9 {'PASSED' if not failed_steps else 'FAILED'}: {len(RESULTS) - len(failed_steps)}/{len(RESULTS)} steps as expected")
summary = {"check": 9, "passed": not failed_steps, "steps": RESULTS}
if failed_steps and fail_on_mismatch:
    raise RuntimeError(f"D10 steps differ from the expected results: {failed_steps}")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

notebookutils.notebook.exit(json.dumps(summary, default=str))

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }
