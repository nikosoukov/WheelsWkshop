#!/usr/bin/env python3
"""
D10 reset - back to the pre-demo state, for rehearsals and after the session. Demo environments only (DEV, QA).

  python demos/D10/d10_reset.py --env DEV --dry-run
  python demos/D10/d10_reset.py --env DEV            # asks for confirmation
  python demos/D10/d10_reset.py --env QA --yes

Steps: 1 nb_seed_bronze_fuel batch=reset (drop + recreate lh_bronze.dbo.fuel_transaction with change data feed on,
version 0) -> 2 batch=1 (50,000 rows, version 1) -> 3 src/writeback-db/seed/reset_writeback_demo.sql (empty wb tables,
watermark -1, run log cleared) -> 4 demos/D10/d10_preflight.py. Schema, grants, items and schedules are untouched
(use d10_prepare.py for those). Order matters: Bronze restarts at version 0, so the target watermark must go back to -1.
"""
from __future__ import annotations

import argparse
import pathlib
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from d10_prepare import (StepFailed, preflight_command, reset_target_command, run_cmd, seed_bronze,  # noqa: E402
                         show)
from common.kitconfig import load_config, writeback_cfg  # noqa: E402  (deploy/ is on sys.path via d10_prepare)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA"])
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--yes", action="store_true", help="do not ask for confirmation")
    ap.add_argument("--skip-preflight", action="store_true")
    ap.add_argument("--timeout", type=int, default=1800, help="seconds per notebook job")
    args = ap.parse_args()

    wb = writeback_cfg(load_config(), args.env)
    target = wb["target_kind"]
    steps = [
        ("seed-reset", "nb_seed_bronze_fuel batch=reset (drop + create, CDF on, version 0)",
         lambda: seed_bronze(args.env, ("reset",), args.timeout), "Fabric Job Scheduler: RunNotebook nb_seed_bronze_fuel {batch: reset} -> wait"),
        ("seed-batch-1", "nb_seed_bronze_fuel batch=1 (50,000 rows, version 1)",
         lambda: seed_bronze(args.env, ("1",), args.timeout), "Fabric Job Scheduler: RunNotebook nb_seed_bronze_fuel {batch: 1} -> wait"),
        ("reset-target", "reset_writeback_demo.sql (empty wb tables, watermark -1)",
         lambda: run_cmd(reset_target_command(args.env)), show(reset_target_command(args.env))),
        ("preflight", "d10_preflight.py",
         lambda: run_cmd(preflight_command(args.env, target)), show(preflight_command(args.env, target))),
    ]
    if args.skip_preflight:
        steps = steps[:-1]
    print(f"D10 reset - {args.env} - target {target} - {'DRY RUN (nothing is executed)' if args.dry_run else 'RUN'}")
    for i, (name, title, _, what) in enumerate(steps, 1):
        print(f"  {i}/{len(steps)}  {name:<13} {title}\n{'':>20}{what}")
    if args.dry_run:
        return 0
    if not wb["enabled"]:
        print(f"writeback is disabled for {args.env}")
        return 2
    if not args.yes:
        if not sys.stdin.isatty():
            print("Stopped: pass --yes for unattended runs.")
            return 2
        if input(f"Reset the D10 demo data in {args.env}? Type {args.env} to continue: ").strip() != args.env:
            print("Aborted.")
            return 2
    for i, (name, title, action, _) in enumerate(steps, 1):
        print(f"\n== [{i}/{len(steps)}] {name}: {title} ==", flush=True)
        t0 = time.time()
        try:
            action()
        except (StepFailed, Exception) as exc:  # noqa: BLE001
            print(f"FAILED at {name}: {exc}")
            return 1
        print(f"   done in {time.time() - t0:.0f}s")
    print(f"\nD10 reset complete in {args.env}: Bronze batch 1 (version 1), watermark -1, target empty.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
