# Fabric notebook source

# METADATA ********************

# META {
# META   "kernel_info": {
# META     "name": "synapse_pyspark"
# META   },
# META   "dependencies": {}
# META }

# MARKDOWN ********************

# # nb_refresh_sql_endpoint (illustrative)
# 
# **First step of every Gold run.** T-SQL in `wh_gold` reads Silver through `lh_silver_sc` (read-only table
# shortcuts). Those reads go through the lakehouse **SQL analytics endpoint**, whose metadata sync is
# asynchronous. This notebook calls the GA REST API
# `POST /v1/workspaces/{workspaceId}/sqlEndpoints/{sqlEndpointId}/refreshMetadata` (long-running operation)
# for the tables this run needs (max 25 per request), and **fails** if any table reports `Failure`.
# 
# Request body: `{"tables": [{"schema": "dbo", "tableNames": ["vehicle", ...]}]}` - response
# `{"value": [{"tableName", "status": "Success|Failure|NotRun", "lastSuccessfulSyncDateTime", "error"}]}`.
# The executing identity needs Contributor (or higher) on the workspace that holds `lh_silver_sc`.

# PARAMETERS CELL ********************

tables_csv = "dbo.client,dbo.driver,dbo.merchant,dbo.vehicle,dbo.fuel_transaction,dbo.odometer_reading"
run_id = "manual"
# Replaced per environment by fabric-cicd parameter.yml (find_replace). Placeholders are documented in docs/PLACEHOLDERS.md.
data_workspace_id = "5ca1ab1e-0000-4000-8000-00000000d001"
lh_silver_sc_sql_endpoint_id = "5ca1ab1e-0000-4000-8000-00000000d003"
fail_on_not_run = False
timeout_minutes = 15

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

import json
import time

import requests

try:
    import notebookutils  # available in the Fabric runtime
except ImportError:  # local syntax checks
    notebookutils = None

API = "https://api.fabric.microsoft.com/v1"
MAX_TABLES_PER_REQUEST = 25


def get_token() -> str:
    """Token for the Fabric REST API as the identity executing this notebook."""
    try:
        return notebookutils.credentials.getToken("pbi")
    except Exception:  # older runtimes
        from notebookutils import mssparkutils
        return mssparkutils.credentials.getToken("pbi")


def headers() -> dict:
    return {"Authorization": f"Bearer {get_token()}", "Content-Type": "application/json"}


def parse_tables(csv: str) -> dict:
    """'dbo.vehicle,dbo.client' -> {'dbo': ['client', 'vehicle']}"""
    by_schema: dict = {}
    for raw in [t.strip() for t in csv.split(",") if t.strip()]:
        schema, _, table = raw.rpartition(".")
        by_schema.setdefault(schema or "dbo", set()).add(table)
    return {s: sorted(t) for s, t in by_schema.items()}


def batches(by_schema: dict):
    """Yield request bodies with at most 25 tables each."""
    current, count = [], 0
    for schema, tables in by_schema.items():
        for table in tables:
            if count == MAX_TABLES_PER_REQUEST:
                yield {"tables": current}
                current, count = [], 0
            entry = next((e for e in current if e["schema"] == schema), None)
            if entry is None:
                entry = {"schema": schema, "tableNames": []}
                current.append(entry)
            entry["tableNames"].append(table)
            count += 1
    if current:
        yield {"tables": current}


def wait_lro(response: requests.Response, timeout_s: int) -> dict:
    """Polls a Fabric long-running operation and returns the final result payload."""
    if response.status_code == 200:
        return response.json()
    if response.status_code != 202:
        raise RuntimeError(f"refreshMetadata HTTP {response.status_code}: {response.text}")
    op_url = response.headers.get("Location")
    retry_after = int(response.headers.get("Retry-After", "5"))
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        time.sleep(retry_after)
        r = requests.get(op_url, headers=headers(), timeout=60)
        if r.status_code == 429:
            retry_after = int(r.headers.get("Retry-After", "10"))
            continue
        r.raise_for_status()
        body = r.json() if r.content else {}
        status = body.get("status")
        if status in ("Succeeded", "Completed"):
            res = requests.get(op_url.rstrip("/") + "/result", headers=headers(), timeout=60)
            if res.status_code == 200 and res.content:
                return res.json()
            return body
        if status in ("Failed", "Cancelled"):
            raise RuntimeError(f"refreshMetadata operation {status}: {json.dumps(body)[:2000]}")
        retry_after = int(r.headers.get("Retry-After", str(retry_after)))
    raise TimeoutError(f"refreshMetadata did not finish within {timeout_s}s")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

url = f"{API}/workspaces/{data_workspace_id}/sqlEndpoints/{lh_silver_sc_sql_endpoint_id}/refreshMetadata"
by_schema = parse_tables(tables_csv)
print(f"run_id={run_id} endpoint={lh_silver_sc_sql_endpoint_id} tables={by_schema}")

results = []
for body in batches(by_schema):
    for attempt in range(5):
        resp = requests.post(url, headers=headers(), json=body, timeout=120)
        if resp.status_code == 429 or (resp.status_code >= 400 and "LockConflict" in resp.text):
            time.sleep(int(resp.headers.get("Retry-After", "15")))
            continue
        break
    payload = wait_lro(resp, timeout_minutes * 60)
    results.extend(payload.get("value", []))

failed = [r for r in results if r.get("status") == "Failure"]
not_run = [r for r in results if r.get("status") == "NotRun"]
for r in results:
    print(f"{str(r.get('tableName')):<40} {str(r.get('status')):<8} lastSuccess={r.get('lastSuccessfulSyncDateTime')}")

if failed or (fail_on_not_run and not_run):
    detail = "; ".join(f"{r.get('tableName')}: {(r.get('error') or {}).get('errorCode')} {(r.get('error') or {}).get('message')}" for r in failed)
    raise RuntimeError(f"SQL endpoint metadata sync failed for {len(failed)} table(s): {detail}")

if notebookutils is not None:
    notebookutils.notebook.exit(json.dumps({"run_id": run_id, "tables": len(results), "failed": len(failed), "not_run": len(not_run)}))

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }
