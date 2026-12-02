#!/usr/bin/env python3
"""Creates or updates the schedule of pl_writeback (INGESTION-ENGINE) with the Fabric Job Scheduler REST API.

Schedules are not part of the item definition that fabric-cicd deploys, so this script owns them. The schedule is
created DISABLED by default: on the demo day the first writeback run (run 1) must be the one you start live.

  python deploy/cicd/set_writeback_schedule.py --env DEV                    # create/update, disabled
  python deploy/cicd/set_writeback_schedule.py --env DEV --enable           # every writeback.schedule_interval_minutes
  python deploy/cicd/set_writeback_schedule.py --env DEV --enable --interval 30
  python deploy/cicd/set_writeback_schedule.py --env DEV --disable

"After Bronze lands": a fixed interval is the simple option; the event-shaped option is an Invoke pipeline activity
calling pl_writeback at the end of the Bronze ingestion pipeline (no schedule needed).
REST: GET|POST /v1/workspaces/{ws}/items/{id}/jobs/Pipeline/schedules, PATCH .../schedules/{scheduleId}.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from bootstrap.bootstrap_fabric import FabricClient  # noqa: E402
from common.kitconfig import load_config, resolved_path, workspace_name, writeback_cfg  # noqa: E402

PIPELINE = "pl_writeback"
JOB_TYPE = "Pipeline"


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA", "PROD"])
    state = ap.add_mutually_exclusive_group()
    state.add_argument("--enable", action="store_true")
    state.add_argument("--disable", action="store_true", help="default when neither flag is given")
    ap.add_argument("--interval", type=int, help="minutes between runs (default: writeback.schedule_interval_minutes)")
    ap.add_argument("--timezone", default="Central Standard Time", help="Windows time zone id of the schedule")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    cfg = load_config()
    wb = writeback_cfg(cfg, args.env)
    if not wb["enabled"]:
        print(f"writeback is disabled for {args.env} (environments.{args.env}.writeback.enabled) - nothing to do")
        return 0
    interval = int(args.interval or wb.get("schedule_interval_minutes") or 60)
    enabled = bool(args.enable)

    from common.fabric_sql import get_credential  # Azure CLI by default (KIT_CREDENTIAL=default to change)
    client = FabricClient(get_credential(), dry_run=args.dry_run)

    ws_id = None
    if resolved_path(args.env).exists():
        ws_id = (json.loads(resolved_path(args.env).read_text(encoding="utf-8")).get("workspaces", {})
                 .get("ingestion_engine", {}) or {}).get("id")
    if not ws_id:
        name = workspace_name(cfg, "ingestion_engine", args.env)
        ws = next((w for w in client.list_all("workspaces") if w.get("displayName") == name), None)
        if not ws:
            raise SystemExit(f"workspace {name} not found")
        ws_id = ws["id"]

    item = next((i for i in client.list_all(f"workspaces/{ws_id}/items?type=DataPipeline") if i.get("displayName") == PIPELINE), None)
    if not item:
        raise SystemExit(f"{PIPELINE} not found in workspace {ws_id} - run deploy/cicd/deploy_items.py first")

    now = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    body = {
        "enabled": enabled,
        "configuration": {
            "type": "Cron",
            "interval": interval,
            "startDateTime": now.strftime("%Y-%m-%dT%H:%M:%S"),
            "endDateTime": (now + dt.timedelta(days=365)).strftime("%Y-%m-%dT%H:%M:%S"),
            "localTimeZoneId": args.timezone,
        },
    }
    base = f"workspaces/{ws_id}/items/{item['id']}/jobs/{JOB_TYPE}/schedules"
    existing = client.list_all(base)
    if existing:
        sched = existing[0]
        client.request("PATCH", f"{base}/{sched['id']}", body, write=True)
        print(f"updated schedule {sched['id']} of {PIPELINE}: enabled={enabled}, every {interval} min")
    else:
        client.request("POST", base, body, write=True)
        print(f"created schedule for {PIPELINE}: enabled={enabled}, every {interval} min")
    if not enabled:
        print("Schedule is DISABLED. Enable it after the demo (or when Bronze lands on a fixed cadence): --enable")
    return 0


if __name__ == "__main__":
    sys.exit(main())
