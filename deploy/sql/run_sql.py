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
from common.kitconfig import KIT_ROOT, load_config, load_resolved, writeback_endpoint  # noqa: E402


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
    server, database = target_endpoint(args.env, args.target)
    print(f"-> {args.target} [{database}] on {server}: {path.relative_to(KIT_ROOT)}")
    conn = connect(server, database)
    try:
        for rs in run_script(conn, path, variables):
            for row in rs[:50]:
                print("   ", row)
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
