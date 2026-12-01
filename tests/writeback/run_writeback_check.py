#!/usr/bin/env python3
"""
CHECK 9 - "A Bronze change lands in the SQL database exactly once" (writeback Bronze -> SQL).

Full sequence (runs the Fabric notebooks through the Job Scheduler REST API, then the SQL assertions):
  state check  Bronze holds batch 1 only (50,000 rows) and the target is empty (watermark -1) - the T-minus state
  R1           nb_writeback_bronze_to_sql                      -> (a) 50,000 inserted
  mutate       nb_seed_bronze_fuel batch=mutate                -> 30 new, 120 updated amounts, 15 deleted in Bronze
  FAIL         nb_writeback_bronze_to_sql inject_failure=True  -> (d) job Failed, watermark unchanged
  R2           nb_writeback_bronze_to_sql                      -> (b) 30 inserted, 120 updated, 15 soft-deleted (+ catch-up of d)
  R3           nb_writeback_bronze_to_sql                      -> (c) 0 changes
  asserts      tests/writeback/sql/w01..w06                    -> (e) active rows, SUM(amount), row-hash checksum = Bronze

  python tests/writeback/run_writeback_check.py --env DEV                       # from the T-minus state
  python tests/writeback/run_writeback_check.py --env DEV --reset               # demo only: reset Bronze + target, load batch 1 first
  python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10
        # after running the notebook by hand with run_id D10-R1, D10-FAIL, D10-R2, D10-R3 (the D10 demo)

Auth: azure-identity (az login / OIDC). The caller runs the notebooks, so for target_kind azure_sql it must be a
database user (e.g. member of the server's Entra admin group) - see docs/WRITEBACK.md. Exit code 1 on any FAIL.
REST used: POST /v1/workspaces/{ws}/items/{id}/jobs/instances?jobType=RunNotebook (legacy query form, still
supported) with executionData.parameters, then GET <Location> until Completed / Failed / Cancelled.
"""
from __future__ import annotations

import argparse
import datetime as dt
import pathlib
import sys
import time

KIT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(KIT / "deploy"))
from common.fabric_jobs import FabricApi  # noqa: E402
from common.fabric_sql import connect, get_credential, run_batches, run_script  # noqa: E402
from common.kitconfig import load_config, writeback_cfg, writeback_endpoint  # noqa: E402

SQL_DIR = pathlib.Path(__file__).resolve().parent / "sql"


class Results:
    def __init__(self):
        self.rows: list[tuple[str, str, float, str]] = []

    def add(self, name: str, status: str, secs: float, detail: str) -> None:
        self.rows.append((name, status, secs, detail))
        print(f"  {status:<5} {name} ({secs:.0f}s) {detail[:170]}")

    def table(self) -> int:
        width = max((len(r[0]) for r in self.rows), default=10)
        print("\n" + "=" * (width + 96))
        print(f"{'STEP':<{width}}  {'RESULT':<6} {'SECS':>6}  DETAIL")
        print("-" * (width + 96))
        for name, status, secs, detail in self.rows:
            print(f"{name:<{width}}  {status:<6} {secs:>6.0f}  {detail[:130]}")
        failed = sum(1 for r in self.rows if r[1] == "FAIL")
        print("-" * (width + 96))
        print(f"CHECK 9 {'FAILED' if failed else 'PASSED'}  (PASS={sum(r[1] == 'PASS' for r in self.rows)}  "
              f"SKIP={sum(r[1] == 'SKIP' for r in self.rows)}  FAIL={failed})")
        return 1 if failed else 0


def run_assertion(conn, script: pathlib.Path, prefix: str | None, results: Results) -> None:
    t0 = time.time()
    try:
        variables = {"RunPrefix": prefix} if prefix else {}
        sets = run_script(conn, script, variables)
        last = sets[-1][0] if sets and sets[-1] else {"status": "PASS", "detail": "(no result set)"}
        results.add(f"sql/{script.stem}", str(last.get("status", "PASS")), time.time() - t0, str(last.get("detail", "")))
    except KeyError as exc:
        results.add(f"sql/{script.stem}", "SKIP", time.time() - t0, f"needs --run-prefix ({exc})")
    except Exception as exc:  # THROW from the assertion
        results.add(f"sql/{script.stem}", "FAIL", time.time() - t0, str(exc).replace("\n", " "))


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA", "PROD"])
    ap.add_argument("--run-prefix", help="run id prefix (default CHK9-<UTC timestamp>)")
    ap.add_argument("--assert-only", action="store_true", help="only the SQL assertions (runs already done, e.g. in the D10 demo)")
    ap.add_argument("--reset", action="store_true", help="DEMO ONLY: reset Bronze (batch=reset, then 1) and the target first")
    ap.add_argument("--timeout", type=int, default=1800, help="seconds per notebook run")
    args = ap.parse_args()

    cfg = load_config()
    wb = writeback_cfg(cfg, args.env)
    if not wb["enabled"]:
        print(f"writeback disabled for {args.env}")
        return 0
    kind, server, database = writeback_endpoint(cfg, args.env)
    prefix = args.run_prefix or f"CHK9-{dt.datetime.now(dt.timezone.utc):%Y%m%d-%H%M%S}"
    print(f"CHECK 9 - {args.env} - target {kind}: {database} @ {server} - run prefix {prefix}")

    credential = get_credential()
    results = Results()
    conn = connect(server, database, credential)
    try:
        if not args.assert_only:
            fabric = FabricApi(credential)
            ws_id = fabric.workspace_id(cfg, args.env)
            nb_wb = fabric.item_id(ws_id, "Notebook", "nb_writeback_bronze_to_sql")
            nb_seed = fabric.item_id(ws_id, "Notebook", "nb_seed_bronze_fuel")
            wb_params = {"target_kind": kind,
                         "server": "auto" if kind == "fabric_sqldb" else server,
                         "database": "auto" if kind == "fabric_sqldb" else database,
                         "entity": "fuel_transaction"}

            def step(name: str, nb_id: str, params: dict, expect: str) -> bool:
                t0 = time.time()
                job = fabric.run_notebook(ws_id, nb_id, params, args.timeout)
                status = job.get("status")
                detail = (job.get("failureReason") or {}).get("message", "") if status != "Completed" else (job.get("exitValue") or "")
                ok = (status == "Completed") if expect == "Completed" else (status == "Failed")
                results.add(name, "PASS" if ok else "FAIL", time.time() - t0, f"job {status} (expected {expect}) {detail}")
                return ok

            if args.reset:
                t0 = time.time()
                run_script(conn, KIT / "src" / "writeback-db" / "seed" / "reset_writeback_demo.sql")
                results.add("reset/target", "PASS", time.time() - t0, "wb tables truncated, watermark -1")
                if not step("reset/bronze", nb_seed, {"batch": "reset"}, "Completed"):
                    return results.table()
                if not step("seed/batch_1", nb_seed, {"batch": "1"}, "Completed"):
                    return results.table()
            state = run_batches(conn, ["SELECT (SELECT last_bronze_version FROM wb.writeback_watermark WHERE entity_name = 'fuel_transaction') AS wm, "
                                       "(SELECT COUNT_BIG(*) FROM wb.fuel_transaction) AS n"])[0][0]
            if int(state["wm"]) != -1 or int(state["n"]) != 0:
                results.add("state/start", "FAIL", 0, f"target not empty (watermark {state['wm']}, {state['n']} rows): "
                                                     "use --reset (demo) or --assert-only")
                return results.table()
            results.add("state/start", "PASS", 0, "target empty, watermark -1 (writeback run 0 not yet executed)")

            step("run/R1", nb_wb, {**wb_params, "run_id": f"{prefix}-R1", "inject_failure": False}, "Completed")
            step("seed/mutate", nb_seed, {"batch": "mutate"}, "Completed")
            step("run/FAIL (inject_failure)", nb_wb, {**wb_params, "run_id": f"{prefix}-FAIL", "inject_failure": True}, "Failed")
            step("run/R2", nb_wb, {**wb_params, "run_id": f"{prefix}-R2", "inject_failure": False}, "Completed")
            step("run/R3", nb_wb, {**wb_params, "run_id": f"{prefix}-R3", "inject_failure": False}, "Completed")

        for script in sorted(SQL_DIR.glob("w0*.sql")):
            run_assertion(conn, script, prefix if (args.run_prefix or not args.assert_only) else None, results)
    finally:
        conn.close()
    return results.table()


if __name__ == "__main__":
    sys.exit(main())
