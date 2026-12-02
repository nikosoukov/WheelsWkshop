#!/usr/bin/env python3
"""
D10 preflight - is this environment READY for the live writeback demo? Green/red checks; exit code 1 on any RED.

  python demos/D10/d10_preflight.py --env DEV
  python demos/D10/d10_preflight.py --env QA --target azure_sql
  python demos/D10/d10_preflight.py --env DEV --offline        # config-only checks (no Fabric / SQL calls)

Ready state = Bronze batch 1 only, nothing written back yet ("writeback run 0 not executed"):

  config   writeback enabled; --target = writeback.target_kind; no placeholder in the REQUIRED writeback settings
           (optional connections may stay <PLACEHOLDER>: reported as INFO); parameter files in sync; resolved ids present
  fabric   lh_bronze, nb_seed_bronze_fuel, nb_writeback_bronze_to_sql, nb_d10_demo_driver, pl_writeback (+ sqldb_writeback
           for fabric_sqldb) deployed in INGESTION-ENGINE; every pl_writeback schedule disabled
  bronze   lh_bronze.dbo.fuel_transaction exists, change data feed ON, latest Delta version = 1, 50,000 rows
  sql      sqldb_writeback reachable; wb objects present; entity row; watermark -1; wb.fuel_transaction empty;
           workspace identity user with db_datareader, db_datawriter, EXECUTE on wb, ALTER on wb_stg

How the Bronze checks work (no Spark): the Delta transaction log is read over OneLake's ADLS Gen2-compatible DFS
endpoint (https://onelake.dfs.fabric.microsoft.com/<workspaceId>/<lakehouseId>/Tables/dbo/fuel_transaction/_delta_log):
the latest commit file gives the version, the latest metaData action gives delta.enableChangeDataFeed, and the add/remove
actions with their numRecords statistics give the row count. If statistics are missing or a checkpoint is present, the
row count falls back to the lakehouse SQL analytics endpoint (refreshMetadata for that table first, then COUNT_BIG(*)).
The equivalent Spark checks for a notebook are in demos/D10/d10_bronze_checks.sql.

Auth: Azure CLI sign-in (az login) by default; KIT_CREDENTIAL=default switches to DefaultAzureCredential. Scopes: Fabric API, OneLake storage, SQL database.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys
from typing import Any

KIT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(KIT / "deploy"))
from common.kitconfig import (is_placeholder, load_config, load_resolved, resolved_path,  # noqa: E402
                              writeback_cfg, writeback_endpoint)

BRONZE_LAKEHOUSE, BRONZE_SCHEMA, BRONZE_TABLE = "lh_bronze", "dbo", "fuel_transaction"
EXPECTED_VERSION, EXPECTED_ROWS = 1, 50000
WB_OBJECTS = ["wb.fuel_transaction", "wb_stg.fuel_transaction", "wb.writeback_entity", "wb.writeback_watermark",
              "wb.writeback_run", "wb.usp_merge_fuel_transaction", "wb.usp_log_writeback_run",
              "wb.usp_record_source_totals", "wb.v_writeback_status"]
WRITEBACK_FOLDERS = ("src/fabric/ingestion-writeback/parameter.yml", "src/fabric/demo-ingestion/parameter.yml")
GREEN, RED, INFO, SKIP = "GREEN", "RED", "INFO", "SKIP"


class Report:
    def __init__(self) -> None:
        self.rows: list[tuple[str, str, str]] = []

    def add(self, name: str, status: str, detail: str = "") -> str:
        self.rows.append((name, status, detail))
        return status

    def print(self, title: str) -> int:
        tty = sys.stdout.isatty()
        color = {GREEN: "\033[32m", RED: "\033[31m", INFO: "\033[36m", SKIP: "\033[90m"} if tty else {}
        reset = "\033[0m" if tty else ""
        width = max((len(r[0]) for r in self.rows), default=10)
        print(f"\n{title}\n" + "=" * (width + 100))
        for name, status, detail in self.rows:
            print(f"{name:<{width}}  {color.get(status, '')}{status:<5}{reset}  {detail}")
        reds = [r for r in self.rows if r[1] == RED]
        print("-" * (width + 100))
        print(f"GREEN={sum(r[1] == GREEN for r in self.rows)}  RED={len(reds)}  INFO={sum(r[1] == INFO for r in self.rows)}  "
              f"SKIP={sum(r[1] == SKIP for r in self.rows)}  ->  {'NOT READY' if reds else 'READY for D10'}")
        return 1 if reds else 0


# ------------------------------------------------------------------------------------------------ Delta log
def analyze_delta_log(commits: dict[int, str], has_checkpoint: bool = False) -> dict[str, Any]:
    """Replays JSON commit files {version: text}. Returns latest version, CDF flag and row count (None if unknown)."""
    if not commits:
        return {"exists": False, "latest_version": None, "cdf_enabled": False, "rows": None, "files": 0}
    active: dict[str, int | None] = {}
    cdf = False
    for version in sorted(commits):
        for line in commits[version].splitlines():
            if not line.strip():
                continue
            action = json.loads(line)
            if "metaData" in action:
                conf = action["metaData"].get("configuration") or {}
                cdf = str(conf.get("delta.enableChangeDataFeed", "false")).lower() == "true"
            elif "add" in action:
                stats = action["add"].get("stats")
                n = None
                if stats:
                    try:
                        n = int(json.loads(stats).get("numRecords"))
                    except (ValueError, TypeError):
                        n = None
                active[action["add"]["path"]] = n
            elif "remove" in action:
                active.pop(action["remove"]["path"], None)
    unknown = has_checkpoint or any(v is None for v in active.values())
    return {"exists": True, "latest_version": max(commits), "cdf_enabled": cdf,
            "rows": None if unknown else sum(active.values()), "files": len(active)}


def read_delta_log(api, ws_id: str, lh_id: str) -> tuple[dict[int, str], bool]:
    directory = f"{lh_id}/Tables/{BRONZE_SCHEMA}/{BRONZE_TABLE}/_delta_log"
    paths = api.onelake_list(ws_id, directory)
    commits, checkpoint = {}, False
    for p in paths:
        name = p.get("name", "").rsplit("/", 1)[-1]
        if re.fullmatch(r"\d{20}\.json", name):
            commits[int(name[:20])] = api.onelake_read(ws_id, f"{directory}/{name}")
        elif "checkpoint" in name:
            checkpoint = True
    return commits, checkpoint


# ------------------------------------------------------------------------------------------------ checks
def check_config(cfg: dict, env: str, target: str | None, rep: Report) -> dict:
    wb = writeback_cfg(cfg, env)
    rep.add("config/writeback.enabled", GREEN if wb["enabled"] else RED,
            "true" if wb["enabled"] else f"environments.{env}.writeback.enabled is false")
    kind = wb["target_kind"]
    if target and target != kind:
        rep.add("config/target_kind", RED, f"--target {target} but environments.{env}.writeback.target_kind = {kind}")
    else:
        rep.add("config/target_kind", GREEN, kind)
    server, database = str(wb["server"]), str(wb["database"])
    if kind == "fabric_sqldb":
        bad = [k for k, v in (("server", server), ("database", database)) if v != "auto" and is_placeholder(v)]
        rep.add("config/server+database", RED if bad else GREEN,
                f"placeholder in {bad}" if bad else f"{server} / {database} (auto = sqldb_writeback in INGESTION-ENGINE)")
    else:
        bad = [k for k, v in (("server", server), ("database", database)) if v == "auto" or is_placeholder(v)]
        rep.add("config/server+database", RED if bad else GREEN,
                f"azure_sql needs real values for {bad} (printed by deploy_writeback_hyperscale.sh)" if bad else f"{server} / {database}")
        az = wb["azure_sql"]
        missing = [k for k in ("subscription_id", "resource_group", "location", "server_name", "entra_admin_group_name",
                               "entra_admin_group_object_id") if is_placeholder(str(az.get(k) or ""))]
        if is_placeholder(str(cfg["kit"].get("tenant_id") or "")):
            missing.append("kit.tenant_id")
        rep.add("config/azure_sql block", RED if missing else GREEN, f"placeholders: {missing}" if missing else "filled")
    rep.add("config/identity_name", GREEN if wb["identity_name"] else RED, wb["identity_name"] or "empty")
    for name, conn in wb["connections"].items():
        if is_placeholder(str(conn or "")):
            rep.add(f"config/connections.{name}", INFO, f"optional, not set ({conn or 'empty'}) - does not block D10")
        else:
            rep.add(f"config/connections.{name}", GREEN, conn)
    return wb


def check_parameter_files(cfg: dict, env: str, rep: Report) -> None:
    try:
        sys.path.insert(0, str(KIT / "deploy" / "cicd"))
        from generate_parameter_files import build  # noqa: E402
        generated = build(cfg)
    except Exception as exc:  # noqa: BLE001
        rep.add("config/parameter files", RED, f"cannot generate: {exc}")
        return
    for rel in WRITEBACK_FOLDERS:
        path = KIT / rel
        on_disk = path.read_text(encoding="utf-8") if path.exists() else ""
        unresolved = [ln.strip() for ln in on_disk.splitlines() if ln.strip().startswith(f"{env}:") and re.search(r'"<[A-Z0-9_]+>"', ln)]
        if on_disk != generated.get(rel):
            rep.add(f"config/{rel.split('/')[2]} parameter.yml", RED, "stale - run python deploy/cicd/generate_parameter_files.py")
        elif unresolved:
            rep.add(f"config/{rel.split('/')[2]} parameter.yml", RED, f"placeholders for {env}: {unresolved[:2]}")
        else:
            rep.add(f"config/{rel.split('/')[2]} parameter.yml", GREEN, "in sync, no placeholder for this environment")


def check_resolved(env: str, rep: Report) -> dict:
    if not resolved_path(env).exists():
        rep.add("config/resolved ids", RED, f"config/resolved.{env}.json missing - run deploy/bootstrap/bootstrap_fabric.py --env {env}")
        return {}
    res = load_resolved(env)
    ing = (res.get("workspaces") or {}).get("ingestion_engine") or {}
    rep.add("config/resolved ids", GREEN if ing.get("id") else RED,
            f"INGESTION-ENGINE {ing.get('id')}" if ing.get("id") else "INGESTION-ENGINE workspace id missing - re-run bootstrap")
    app = (ing.get("identity") or {}).get("applicationId")
    rep.add("config/INGESTION-ENGINE identity", GREEN if app else RED,
            f"applicationId {app}" if app else "workspace identity not provisioned / not resolved - run bootstrap")
    return res


def check_fabric(api, cfg: dict, env: str, wb: dict, rep: Report) -> tuple[str | None, str | None]:
    try:
        ws_id = api.workspace_id(cfg, env)
    except Exception as exc:  # noqa: BLE001
        rep.add("fabric/INGESTION-ENGINE", RED, str(exc)[:160])
        return None, None
    items = api.items(ws_id)
    by = {(i.get("type"), i.get("displayName")): i["id"] for i in items}
    expected = [("Lakehouse", "lh_bronze"), ("Notebook", "nb_seed_bronze_fuel"), ("Notebook", "nb_writeback_bronze_to_sql"),
                ("Notebook", "nb_d10_demo_driver"), ("DataPipeline", "pl_writeback")]
    if wb["target_kind"] == "fabric_sqldb":
        expected.append(("SQLDatabase", "sqldb_writeback"))
    for typ, name in expected:
        rep.add(f"fabric/{name}", GREEN if (typ, name) in by else RED,
                f"{typ} deployed" if (typ, name) in by else f"{typ} missing - deploy_items.py --include-demo / bootstrap")
    pl = by.get(("DataPipeline", "pl_writeback"))
    if pl:
        sched = api.schedules(ws_id, pl, "Pipeline")
        enabled = [s.get("id") for s in sched if s.get("enabled")]
        if enabled:
            rep.add("fabric/pl_writeback schedule", RED, f"ENABLED schedule(s) {enabled} - set_writeback_schedule.py --env {env} --disable")
        else:
            rep.add("fabric/pl_writeback schedule", GREEN, f"{len(sched)} schedule(s), all disabled" if sched else "no schedule (nothing fires)")
    else:
        rep.add("fabric/pl_writeback schedule", SKIP, "pl_writeback not deployed")
    return ws_id, by.get(("Lakehouse", "lh_bronze"))


def bronze_count_via_sql_endpoint(credential, env: str, resolved: dict) -> int:
    from bootstrap.bootstrap_fabric import FabricClient
    from common.fabric_sql import connect, run_batches
    lh = (resolved.get("items") or {}).get("lh_bronze") or {}
    ws_id = ((resolved.get("workspaces") or {}).get("ingestion_engine") or {}).get("id")
    if not (lh.get("sql_endpoint_id") and lh.get("sql_endpoint") and ws_id):
        raise RuntimeError("lh_bronze SQL endpoint not in resolved ids - re-run bootstrap --resolve-only")
    FabricClient(credential, dry_run=False).request(
        "POST", f"workspaces/{ws_id}/sqlEndpoints/{lh['sql_endpoint_id']}/refreshMetadata",
        {"tables": [{"schema": BRONZE_SCHEMA, "tableNames": [BRONZE_TABLE]}]})
    conn = connect(lh["sql_endpoint"], BRONZE_LAKEHOUSE, credential)
    try:
        return int(run_batches(conn, [f"SELECT COUNT_BIG(*) AS n FROM {BRONZE_SCHEMA}.{BRONZE_TABLE}"])[0][0]["n"])
    finally:
        conn.close()


def check_bronze(api, ws_id: str | None, lh_id: str | None, credential, env: str, resolved: dict, rep: Report) -> None:
    name = f"{BRONZE_LAKEHOUSE}.{BRONZE_SCHEMA}.{BRONZE_TABLE}"
    if not (ws_id and lh_id):
        rep.add(f"bronze/{name}", SKIP, "lh_bronze not found")
        return
    try:
        commits, checkpoint = read_delta_log(api, ws_id, lh_id)
    except Exception as exc:  # noqa: BLE001
        rep.add(f"bronze/{name}", RED, f"cannot read the Delta log over OneLake: {str(exc)[:140]}")
        return
    log = analyze_delta_log(commits, checkpoint)
    if not log["exists"]:
        rep.add("bronze/table exists", RED, f"no _delta_log - run nb_seed_bronze_fuel batch=reset then batch=1")
        return
    rep.add("bronze/table exists", GREEN, f"{name} ({log['files']} data files)")
    rep.add("bronze/change data feed", GREEN if log["cdf_enabled"] else RED,
            "delta.enableChangeDataFeed = true" if log["cdf_enabled"] else "CDF is OFF - recreate with nb_seed_bronze_fuel batch=reset")
    v = log["latest_version"]
    rep.add("bronze/latest version", GREEN if v == EXPECTED_VERSION else RED,
            f"{v}" + ("" if v == EXPECTED_VERSION else f" (expected {EXPECTED_VERSION}: batch=reset then batch=1 only)"))
    rows, source = log["rows"], "Delta log statistics"
    if rows is None:
        try:
            rows, source = bronze_count_via_sql_endpoint(credential, env, resolved), "SQL analytics endpoint COUNT_BIG(*)"
        except Exception as exc:  # noqa: BLE001
            rep.add("bronze/rows", RED, f"statistics missing and SQL endpoint count failed: {str(exc)[:120]}")
            return
    rep.add("bronze/rows", GREEN if rows == EXPECTED_ROWS else RED, f"{rows:,} ({source}; expected {EXPECTED_ROWS:,})")


def check_sql(conn, wb: dict, rep: Report) -> None:
    cur = conn.cursor()

    def scalar(sql: str, *params):
        cur.execute(sql, *params)
        row = cur.fetchone()
        return row[0] if row else None

    missing = [o for o in WB_OBJECTS if scalar("SELECT OBJECT_ID(?)", o) is None]
    rep.add("sql/wb objects", RED if missing else GREEN, f"missing {missing}" if missing else f"{len(WB_OBJECTS)} objects present")
    if missing:
        return
    n = scalar("SELECT COUNT(*) FROM wb.writeback_entity WHERE entity_name = 'fuel_transaction' AND is_active = 1")
    rep.add("sql/wb.writeback_entity row", GREEN if n == 1 else RED, "fuel_transaction active" if n == 1 else "missing - re-publish the dacpac")
    wm = scalar("SELECT last_bronze_version FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction'")
    rep.add("sql/watermark", GREEN if wm == -1 else RED, f"{wm}" + ("" if wm == -1 else " (expected -1: run d10_reset.py)"))
    rows = scalar("SELECT COUNT_BIG(*) FROM wb.fuel_transaction")
    rep.add("sql/wb.fuel_transaction rows", GREEN if rows == 0 else RED, f"{rows}" + ("" if rows == 0 else " (expected 0: run d10_reset.py)"))
    runs = scalar("SELECT COUNT_BIG(*) FROM wb.writeback_run")
    rep.add("sql/wb.writeback_run rows", GREEN if runs == 0 else INFO,
            f"{runs}" + ("" if runs == 0 else " earlier runs logged - harmless, d10_reset.py clears them"))
    name = wb["identity_name"]
    cur.execute("""
        SELECT (SELECT COUNT(*) FROM sys.database_principals WHERE name = ?) AS user_exists,
               (SELECT COUNT(*) FROM sys.database_role_members AS rm
                  JOIN sys.database_principals AS r ON r.principal_id = rm.role_principal_id
                  JOIN sys.database_principals AS m ON m.principal_id = rm.member_principal_id
                 WHERE m.name = ? AND r.name = 'db_datareader') AS is_reader,
               (SELECT COUNT(*) FROM sys.database_role_members AS rm
                  JOIN sys.database_principals AS r ON r.principal_id = rm.role_principal_id
                  JOIN sys.database_principals AS m ON m.principal_id = rm.member_principal_id
                 WHERE m.name = ? AND r.name = 'db_datawriter') AS is_writer,
               (SELECT COUNT(*) FROM sys.database_permissions AS p
                  JOIN sys.database_principals AS g ON g.principal_id = p.grantee_principal_id
                 WHERE g.name = ? AND p.class_desc = 'SCHEMA' AND p.major_id = SCHEMA_ID('wb')
                   AND p.permission_name = 'EXECUTE' AND p.state IN ('G', 'W')) AS exec_wb,
               (SELECT COUNT(*) FROM sys.database_permissions AS p
                  JOIN sys.database_principals AS g ON g.principal_id = p.grantee_principal_id
                 WHERE g.name = ? AND p.class_desc = 'SCHEMA' AND p.major_id = SCHEMA_ID('wb_stg')
                   AND p.permission_name = 'ALTER' AND p.state IN ('G', 'W')) AS alter_stg
        """, name, name, name, name, name)
    r = cur.fetchone()
    if not r or not r[0]:
        rep.add("sql/identity user", RED, f"[{name}] not a database user - run the grants (d10_prepare.py --from grants)")
        return
    lacking = [label for label, ok in (("db_datareader", r[1]), ("db_datawriter", r[2]), ("EXECUTE on wb", r[3]),
                                       ("ALTER on wb_stg", r[4])) if not ok]
    rep.add("sql/identity user", RED if lacking else GREEN,
            f"[{name}] missing {lacking}" if lacking else f"[{name}] db_datareader, db_datawriter, EXECUTE wb, ALTER wb_stg")


def run(env: str, target: str | None, offline: bool) -> Report:
    rep = Report()
    cfg = load_config()
    wb = check_config(cfg, env, target, rep)
    check_parameter_files(cfg, env, rep)
    resolved = check_resolved(env, rep)
    if offline:
        for area in ("fabric/items + schedule", "bronze/delta log", "sql/writeback database"):
            rep.add(area, SKIP, "--offline")
        return rep
    from common.fabric_jobs import FabricApi
    from common.fabric_sql import connect, get_credential
    credential = get_credential()
    api = FabricApi(credential)
    ws_id, lh_id = check_fabric(api, cfg, env, wb, rep)
    check_bronze(api, ws_id, lh_id, credential, env, resolved, rep)
    try:
        kind, server, database = writeback_endpoint(cfg, env)
        conn = connect(server, database, credential)
    except Exception as exc:  # noqa: BLE001
        rep.add("sql/connect", RED, f"{str(exc)[:180]}")
        return rep
    rep.add("sql/connect", GREEN, f"{kind}: {database} @ {server}")
    try:
        check_sql(conn, wb, rep)
    finally:
        conn.close()
    return rep


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA"])
    ap.add_argument("--target", choices=["fabric_sqldb", "azure_sql"], help="assert the configured writeback target")
    ap.add_argument("--offline", action="store_true", help="config checks only (no Fabric, OneLake or SQL calls)")
    ap.add_argument("--json", action="store_true", help="also print the result as JSON")
    args = ap.parse_args()
    rep = run(args.env, args.target, args.offline)
    code = rep.print(f"D10 preflight - {args.env}" + (" (offline)" if args.offline else ""))
    if args.json:
        print(json.dumps([{"check": n, "status": s, "detail": d} for n, s, d in rep.rows], indent=2))
    return code


if __name__ == "__main__":
    sys.exit(main())
