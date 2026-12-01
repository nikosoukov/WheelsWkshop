# Fabric notebook source

# METADATA ********************

# META {
# META   "kernel_info": {
# META     "name": "synapse_pyspark"
# META   },
# META   "dependencies": {}
# META }

# MARKDOWN ********************

# # nb_migrate_control_tables  - TEMPLATE (illustrative)
# 
# Copies the Bronze->Silver control rows that live today in a **lakehouse table** into
# `sqldb_control.ctl.ingest_mapping` so that one database holds the whole control plane
# (Bronze->Silver mappings + Silver->Gold entities, dependencies, runs).
# 
# **Before running:** set `source_table_path` to the real control table and adjust `COLUMN_MAP`
# to the real column names - the names below are placeholders, not the partner framework's schema.
# Idempotent: rows are upserted on (target_lakehouse, target_schema, target_table).
# The executing identity needs write access to sqldb_control (Contributor on the workspace or db_datawriter).

# PARAMETERS CELL ********************

# abfss path (or workspace/lakehouse relative path) of the existing control table - PLACEHOLDER
source_table_path = "abfss://<INGESTION_WORKSPACE_ID>@onelake.dfs.fabric.microsoft.com/<CONTROL_LAKEHOUSE_ID>/Tables/dbo/<CONTROL_TABLE>"
source_system_default = "<SOURCE_SYSTEM>"
control_workspace_id = ""          # empty = current workspace (REPORT-ENGINE)
control_database_name = "sqldb_control"
dry_run = True

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

import json

import requests

try:
    import notebookutils
except ImportError:
    notebookutils = None

# target column -> source column in the existing control table (PLACEHOLDER names)
COLUMN_MAP = {
    "source_system": "<src_system_col>",
    "source_schema": "<src_schema_col>",
    "source_table": "<src_table_col>",
    "target_lakehouse": "<target_lakehouse_col>",
    "target_schema": "<target_schema_col>",
    "target_table": "<target_table_col>",
    "load_type": "<load_type_col>",
    "watermark_column": "<watermark_col>",
    "primary_keys": "<pk_cols_col>",
    "cdc_enabled": "<cdc_flag_col>",
    "is_active": "<active_flag_col>",
}


def fabric_token() -> str:
    return notebookutils.credentials.getToken("pbi")


def sql_token() -> str:
    # Audience for Fabric SQL endpoints. Validate the accepted key in your runtime.
    for audience in ("sql", "https://database.windows.net/"):
        try:
            return notebookutils.credentials.getToken(audience)
        except Exception:
            continue
    raise RuntimeError("Could not obtain a SQL access token from notebookutils.")


def resolve_sql_database(workspace_id: str, name: str) -> tuple:
    url = f"https://api.fabric.microsoft.com/v1/workspaces/{workspace_id}/sqlDatabases"
    r = requests.get(url, headers={"Authorization": f"Bearer {fabric_token()}"}, timeout=60)
    r.raise_for_status()
    for item in r.json().get("value", []):
        if item.get("displayName") == name:
            props = item.get("properties", {})
            return props["serverFqdn"].split(",")[0], props["databaseName"]
    raise RuntimeError(f"SQL database {name} not found in workspace {workspace_id}")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

src = spark.read.format("delta").load(source_table_path)
missing = [c for c in COLUMN_MAP.values() if c not in src.columns]
if missing:
    raise ValueError(f"Adjust COLUMN_MAP - columns not found in the source control table: {missing}")

rows = [
    {target: (r[source] if r[source] is not None else None) for target, source in COLUMN_MAP.items()}
    for r in src.select(*COLUMN_MAP.values()).collect()
]
for r in rows:
    r["source_system"] = r["source_system"] or source_system_default
    r["target_schema"] = r["target_schema"] or "dbo"
    r["cdc_enabled"] = 1 if str(r["cdc_enabled"]).lower() in ("1", "true", "y", "yes") else 0
    r["is_active"] = 0 if str(r["is_active"]).lower() in ("0", "false", "n", "no") else 1
print(f"{len(rows)} control rows read from {source_table_path}")
display(spark.createDataFrame(rows[:20])) if rows else None

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

UPSERT = """
MERGE ctl.ingest_mapping AS t
USING (SELECT ? AS source_system, ? AS source_schema, ? AS source_table, ? AS target_lakehouse,
              ? AS target_schema, ? AS target_table, ? AS load_type, ? AS watermark_column,
              ? AS primary_keys, ? AS cdc_enabled, ? AS is_active, ? AS migrated_from) AS s
   ON t.target_lakehouse = s.target_lakehouse AND t.target_schema = s.target_schema AND t.target_table = s.target_table
WHEN MATCHED THEN UPDATE SET source_system = s.source_system, source_schema = s.source_schema,
     source_table = s.source_table, load_type = s.load_type, watermark_column = s.watermark_column,
     primary_keys = s.primary_keys, cdc_enabled = s.cdc_enabled, is_active = s.is_active,
     migrated_from = s.migrated_from, migrated_at = SYSUTCDATETIME()
WHEN NOT MATCHED THEN INSERT (source_system, source_schema, source_table, target_lakehouse, target_schema,
     target_table, load_type, watermark_column, primary_keys, cdc_enabled, is_active, migrated_from)
     VALUES (s.source_system, s.source_schema, s.source_table, s.target_lakehouse, s.target_schema,
     s.target_table, s.load_type, s.watermark_column, s.primary_keys, s.cdc_enabled, s.is_active, s.migrated_from);
"""

if dry_run:
    print("dry_run = True -> nothing written. Set dry_run = False to upsert into ctl.ingest_mapping.")
else:
    workspace_id = control_workspace_id or notebookutils.runtime.context["currentWorkspaceId"]
    server, database = resolve_sql_database(workspace_id, control_database_name)
    jvm = spark._sc._gateway.jvm
    props = jvm.java.util.Properties()
    props.setProperty("accessToken", sql_token())
    url = f"jdbc:sqlserver://{server}:1433;database={database};encrypt=true;trustServerCertificate=false;loginTimeout=60"
    conn = jvm.java.sql.DriverManager.getConnection(url, props)
    try:
        conn.setAutoCommit(False)
        stmt = conn.prepareStatement(UPSERT)
        cols = ["source_system", "source_schema", "source_table", "target_lakehouse", "target_schema", "target_table",
                "load_type", "watermark_column", "primary_keys", "cdc_enabled", "is_active"]
        for r in rows:
            for i, c in enumerate(cols, start=1):
                v = r[c]
                if v is None:
                    stmt.setNull(i, jvm.java.sql.Types.NVARCHAR)
                elif c in ("cdc_enabled", "is_active"):
                    stmt.setInt(i, int(v))
                else:
                    stmt.setString(i, str(v))
            stmt.setString(len(cols) + 1, source_table_path[:256])
            stmt.addBatch()
        stmt.executeBatch()
        conn.commit()
        print(f"Upserted {len(rows)} rows into {database}.ctl.ingest_mapping")
    finally:
        conn.close()

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }
