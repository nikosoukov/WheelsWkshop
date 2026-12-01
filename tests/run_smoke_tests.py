#!/usr/bin/env python3
"""
Smoke tests for one environment: runs every assertion script in tests/sql/wh_gold and
tests/sql/control_db (each THROWs on failure and ends with SELECT status, detail), optionally
re-executes every load procedure to prove idempotency, optionally checks the lh_silver_sc
shortcut targets, and prints a pass/fail table. Exit code 1 if anything failed.

  python tests/run_smoke_tests.py --env DEV
  python tests/run_smoke_tests.py --env QA --rerun --check-shortcuts
  python tests/run_smoke_tests.py --env DEV --only control_db
  python tests/run_smoke_tests.py --env DEV --writeback          # + writeback target: objects ready, parity with Bronze

The full writeback CHECK 9 sequence (notebook runs + assertions) is tests/writeback/run_writeback_check.py.

Auth: azure-identity (az login / OIDC in CI). The caller must be in wh_gold role rls_bypass
(the deployment SP and the engineers group are added by the post-deployment script),
otherwise RLS hides rows and whole-table checks are meaningless.
"""
from __future__ import annotations

import argparse
import datetime as dt
import pathlib
import sys
import time

KIT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(KIT / "deploy"))
from common.fabric_sql import connect, get_credential, run_batches, run_script  # noqa: E402
from common.kitconfig import load_config, load_resolved, writeback_cfg, writeback_endpoint  # noqa: E402

GOLD_TABLES = ["masterdata.dim_client", "masterdata.dim_driver", "masterdata.dim_merchant", "masterdata.dim_vehicle",
               "fuel.fact_fuel_txn", "fuel.fact_asset_snapshot"]


class Results:
    def __init__(self):
        self.rows: list[tuple[str, str, float, str]] = []

    def add(self, name: str, status: str, seconds: float, detail: str) -> None:
        self.rows.append((name, status, seconds, detail))
        print(f"  {status:<5} {name} ({seconds:.1f}s) {detail[:160]}")

    def table(self) -> int:
        width = max(len(r[0]) for r in self.rows) if self.rows else 10
        print("\n" + "=" * (width + 90))
        print(f"{'TEST':<{width}}  {'RESULT':<6} {'SECS':>6}  DETAIL")
        print("-" * (width + 90))
        for name, status, secs, detail in self.rows:
            print(f"{name:<{width}}  {status:<6} {secs:>6.1f}  {detail[:120]}")
        failed = sum(1 for r in self.rows if r[1] == "FAIL")
        passed = sum(1 for r in self.rows if r[1] == "PASS")
        skipped = sum(1 for r in self.rows if r[1] == "SKIP")
        print("-" * (width + 90))
        print(f"PASS={passed}  SKIP={skipped}  FAIL={failed}")
        return 1 if failed else 0


def run_sql_tests(conn, folder: pathlib.Path, results: Results) -> None:
    for script in sorted(folder.glob("*.sql")):
        t0 = time.time()
        try:
            sets = run_script(conn, script)
            last = sets[-1][0] if sets and sets[-1] else {"status": "PASS", "detail": "(no result set)"}
            results.add(f"{folder.name}/{script.stem}", str(last.get("status", "PASS")), time.time() - t0, str(last.get("detail", "")))
        except Exception as exc:  # THROW from the assertion
            results.add(f"{folder.name}/{script.stem}", "FAIL", time.time() - t0, str(exc).replace("\n", " "))


def counts(wh) -> dict[str, int]:
    rs = run_batches(wh, [" UNION ALL ".join(f"SELECT '{t}' AS t, COUNT_BIG(*) AS n FROM {t}" for t in GOLD_TABLES)])
    return {r["t"]: int(r["n"]) for r in rs[0]}


def rerun_idempotency(wh, ctl, results: Results) -> None:
    """Runs every proc twice in wave order (catch-up, then re-run): the 2nd pass must add 0 rows."""
    t0 = time.time()
    order = run_batches(ctl, ["SELECT entity_name, target_proc, wave FROM ctl.v_entity_wave ORDER BY wave, entity_name"])[0]
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
    try:
        for p in (1, 2):
            if p == 2:
                before = counts(wh)
            for row in order:
                run_batches(wh, [f"EXEC {row['target_proc']} @run_id = 'SMOKE-{stamp}-P{p}'"])
        after = counts(wh)
        diff = {t: after[t] - before[t] for t in GOLD_TABLES if after[t] != before[t]}
        if diff:
            results.add("rerun/zero_new_rows", "FAIL", time.time() - t0, f"second pass changed row counts: {diff}")
        else:
            results.add("rerun/zero_new_rows", "PASS", time.time() - t0, f"2nd pass added 0 rows across {len(GOLD_TABLES)} tables")
    except Exception as exc:
        results.add("rerun/zero_new_rows", "FAIL", time.time() - t0, str(exc).replace("\n", " "))


def check_shortcuts(resolved: dict, results: Results) -> None:
    import requests
    t0 = time.time()
    try:
        ws = resolved["workspaces"]["report_data_standard"]["id"]
        lh = resolved["items"]["lh_silver_sc"]["id"]
        expected_ws = resolved["workspaces"]["ingestion_engine"]["id"]
        token = get_credential().get_token("https://api.fabric.microsoft.com/.default").token
        r = requests.get(f"https://api.fabric.microsoft.com/v1/workspaces/{ws}/items/{lh}/shortcuts",
                         headers={"Authorization": f"Bearer {token}"}, timeout=60)
        r.raise_for_status()
        shortcuts = r.json().get("value", [])
        wrong = [s["name"] for s in shortcuts
                 if ((s.get("target") or {}).get("oneLake") or {}).get("workspaceId", "").lower() != (expected_ws or "").lower()]
        status = "FAIL" if wrong or not shortcuts else "PASS"
        detail = f"{len(shortcuts)} shortcuts" + (f"; pointing to another workspace: {wrong}" if wrong else " -> this environment's lh_silver")
        results.add("rest/lh_silver_sc_shortcuts", status, time.time() - t0, detail)
    except Exception as exc:
        results.add("rest/lh_silver_sc_shortcuts", "FAIL", time.time() - t0, str(exc))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA", "PROD"])
    ap.add_argument("--only", choices=["wh_gold", "control_db"])
    ap.add_argument("--rerun", action="store_true", help="re-execute every load proc twice and compare row counts")
    ap.add_argument("--check-shortcuts", action="store_true", help="verify lh_silver_sc shortcut targets via REST")
    ap.add_argument("--writeback", action="store_true",
                    help="also check the writeback target (tests/writeback/sql w00 + w05) when writeback is enabled")
    args = ap.parse_args()

    resolved = load_resolved(args.env)
    results = Results()
    print(f"Smoke tests - {args.env} - {dt.datetime.now(dt.timezone.utc):%Y-%m-%d %H:%M} UTC")
    credential = get_credential()
    wh = ctl = None
    try:
        if args.only in (None, "control_db") or args.rerun:
            c = resolved["items"]["sqldb_control"]
            ctl = connect(c["server"], c["database"], credential)
        if args.only in (None, "wh_gold"):
            w = resolved["items"]["wh_gold"]
            wh = connect(w["server"], w["database"], credential)
            bypass = run_batches(wh, ["SELECT ISNULL(IS_ROLEMEMBER('rls_bypass'), 0) AS b, USER_NAME() AS u"])[0][0]
            print(f"wh_gold caller: {bypass['u']}  rls_bypass={bypass['b']}")
            if not bypass["b"]:
                print("WARNING: caller is not in rls_bypass - RLS will hide rows and whole-table checks may fail.")
        if ctl is not None and args.only in (None, "control_db"):
            run_sql_tests(ctl, KIT / "tests" / "sql" / "control_db", results)
        if wh is not None:
            if args.rerun and ctl is not None:
                rerun_idempotency(wh, ctl, results)
            run_sql_tests(wh, KIT / "tests" / "sql" / "wh_gold", results)
        if args.check_shortcuts:
            check_shortcuts(resolved, results)
        if args.writeback:
            cfg = load_config()
            if writeback_cfg(cfg, args.env)["enabled"]:
                kind, server, database = writeback_endpoint(cfg, args.env)
                print(f"writeback target: {kind} {database} @ {server}")
                wbc = connect(server, database, credential)
                try:
                    folder = KIT / "tests" / "writeback" / "sql"
                    for script in (folder / "w00_schema_ready.sql", folder / "w05_parity_with_bronze.sql"):
                        t0 = time.time()
                        try:
                            sets = run_script(wbc, script)
                            last = sets[-1][0] if sets and sets[-1] else {"status": "PASS", "detail": ""}
                            results.add(f"writeback/{script.stem}", str(last.get("status", "PASS")), time.time() - t0,
                                        str(last.get("detail", "")))
                        except Exception as exc:
                            results.add(f"writeback/{script.stem}", "FAIL", time.time() - t0, str(exc).replace("\n", " "))
                finally:
                    wbc.close()
            else:
                results.add("writeback/enabled", "SKIP", 0.0, f"writeback disabled for {args.env}")
    finally:
        for conn in (wh, ctl):
            if conn is not None:
                conn.close()
    return results.table()


if __name__ == "__main__":
    sys.exit(main())
