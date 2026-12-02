#!/usr/bin/env python3
"""Runs a T-SQL script (GO batches, SQLCMD $(vars), :r includes) against wh_gold, sqldb_control or the
writeback database (sqldb_writeback: SQL database in Fabric or Azure SQL) of one environment, using an Entra
token (azure-identity) and ODBC Driver 18.

  python deploy/sql/run_sql.py --env DEV --target sqldb_control --file src/control-db/seed/control_seed_fuel.sql
  python deploy/sql/run_sql.py --env DEV --target wh_gold --file src/wh-gold/seed/seed_security_demo.sql \
         --var TestUserA=a@contoso.com --var TestUserB=b@contoso.com
  python deploy/sql/run_sql.py --env DEV --target sqldb_writeback --file src/writeback-db/seed/reset_writeback_demo.sql
  python deploy/sql/run_sql.py --env DEV --target sqldb_writeback --print-endpoint   # "<kind>|<server>|<database>"
"""
from __future__ import annotations

import argparse
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from common.fabric_sql import connect, run_script  # noqa: E402
from common.kitconfig import KIT_ROOT, env_cfg, is_placeholder, load_config, load_resolved, writeback_endpoint  # noqa: E402

DENY_HINT = (
    "\nHINT: the wh_gold demo scripts read schema sec, which the SQL consumers group is DENIED (DENY wins over workspace\n"
    "Admin). Your account is probably in grp-fabric-<env>-sql-consumers (directly or nested), or that group and the\n"
    "engineers group are the same group. Remove yourself from the consumers group, then `az logout; az login` and rerun.\n"
    "Check: az ad group member check --group <consumers-group-object-id> --member-id $(az ad signed-in-user show --query id -o tsv)")


def consumers_precheck(env: str) -> None:
    """Stop before a wh_gold seed/reset script when the signed-in user is in the SQL consumers group (error 373, Dec 1 2026)."""
    import shutil
    import subprocess
    try:
        groups = env_cfg(load_config(), env).get("groups") or {}
    except Exception:  # noqa: BLE001
        return
    cons = str((groups.get("sql_consumers") or {}).get("object_id") or "")
    eng = str((groups.get("engineers") or {}).get("object_id") or "")
    if not cons or is_placeholder(cons):
        return
    if eng and cons == eng:
        raise SystemExit(f"environments.{env}.groups: sql_consumers and engineers are the SAME group - the DENY on schema sec "
                         "would hit every engineer. Use two groups.")
    az = shutil.which("az")
    if not az:
        print("WARNING: Azure CLI not found - skipping the SQL consumers membership pre-check")
        return
    me = subprocess.run([az, "ad", "signed-in-user", "show", "--query", "id", "-o", "tsv"], capture_output=True, text=True)
    me_id = me.stdout.strip()
    if me.returncode or not me_id:  # service principal or no Graph read: nothing to check
        return
    chk = subprocess.run([az, "ad", "group", "member", "check", "--group", cons, "--member-id", me_id, "--query", "value", "-o", "tsv"],
                         capture_output=True, text=True)
    if chk.stdout.strip().lower() == "true":
        raise SystemExit("STOP: the signed-in account is a member of the SQL consumers group." + DENY_HINT)


def target_endpoint(env: str, target: str) -> tuple[str, str]:
    if target == "sqldb_writeback":
        _kind, server, database = writeback_endpoint(load_config(), env)
        return server, database
    item = load_resolved(env)["items"].get(target) or {}
    server, database = item.get("server"), item.get("database")
    if not server or not database:
        raise SystemExit(f"{target} server/database missing in config/resolved.{env}.json - rerun bootstrap --resolve-only")
    return server, database


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--env", required=True, choices=["DEV", "QA", "PROD"])
    ap.add_argument("--target", required=True, choices=["wh_gold", "sqldb_control", "sqldb_writeback"])
    ap.add_argument("--file")
    ap.add_argument("--var", action="append", default=[], help="SQLCMD variable Name=Value (repeatable)")
    ap.add_argument("--print-endpoint", action="store_true", help="print '<kind>|<server>|<database>' and exit (sqldb_writeback)")
    ap.add_argument("--skip-precheck", action="store_true", help="skip the SQL consumers membership check (wh_gold seed scripts)")
    args = ap.parse_args()

    if args.print_endpoint:
        if args.target == "sqldb_writeback":
            print("|".join(writeback_endpoint(load_config(), args.env)))
        else:
            print("|".join(("fabric",) + target_endpoint(args.env, args.target)))
        return 0
    if not args.file:
        ap.error("--file is required")

    variables = dict(v.split("=", 1) for v in args.var)
    path = pathlib.Path(args.file)
    if not path.is_absolute():
        path = (KIT_ROOT / path).resolve()
    if not path.exists():
        raise SystemExit(f"File not found: {path} (paths are relative to the kit root {KIT_ROOT})")
    if args.target == "wh_gold" and "seed" in path.parts and not args.skip_precheck:
        consumers_precheck(args.env)
    server, database = target_endpoint(args.env, args.target)
    print(f"-> {args.target} [{database}] on {server}: {path.relative_to(KIT_ROOT)}")
    conn = connect(server, database)
    try:
        for rs in run_script(conn, path, variables):
            for row in rs[:50]:
                print("   ", row)
    except Exception as exc:  # noqa: BLE001
        if "(373)" in str(exc) and args.target == "wh_gold":
            print(DENY_HINT, file=sys.stderr)
        raise
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
