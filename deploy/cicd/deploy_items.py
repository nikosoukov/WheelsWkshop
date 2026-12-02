#!/usr/bin/env python3
"""
Deploys the Fabric item definitions in src/fabric/<workspace-folder> to one environment with
fabric-cicd (>= 1.4): publish_all_items + unpublish_all_orphan_items per workspace folder.

  python deploy/cicd/deploy_items.py --env DEV
  python deploy/cicd/deploy_items.py --env QA --no-unpublish
  python deploy/cicd/deploy_items.py --env DEV --include-demo        # also the demo INGESTION-ENGINE folder
  python deploy/cicd/deploy_items.py --env DEV --with-shortcuts      # also lh_silver_sc + shortcuts (opt-in, see docs)
  python deploy/cicd/deploy_items.py --env DEV --skip-writeback      # leave the writeback items out

Writeback items (src/fabric/ingestion-writeback -> INGESTION-ENGINE) deploy when environments.<ENV>.writeback.enabled
is true. pl_writeback_copy (on-premises low-code path) is published only when writeback.connections.onprem_sql_gateway
is set (not empty / not a <PLACEHOLDER>); otherwise it is excluded from publish.

Order matters: REPORT-BI-STANDARD (sm_fuel) is deployed BEFORE REPORT-ENGINE because the
orchestrator pipeline resolves sm_fuel's id for the model refresh activity.

Notes (fabric-cicd behaviour this script relies on - see docs/DEPLOYMENT.md):
* Warehouse / SQL database items are shells only; their schema ships as DACPACs (deploy/sql).
* Fabric connections are not source-controlled: their IDs are injected by parameter.yml.
* Shortcut publishing requires the feature flag enable_shortcut_publish (only with --with-shortcuts).
* Unpublish is SCOPED with item_name_exclude_regex so shared workspaces (other domains' items) are safe.
* fabric-cicd >= 1.0 requires an explicit token credential.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from common.kitconfig import KIT_ROOT, env_cfg, is_placeholder, load_config, resolved_path, workspace_name, writeback_cfg  # noqa: E402

# (workspace key, repository folder, item types in scope, unpublish protection regex, mode)
# The regex EXCLUDES from unpublish every item whose name is NOT owned by this kit.
FOLDERS = [
    ("report_data_standard", "src/fabric/report-data-standard", ["Lakehouse"],
     r"^(?!lh_silver_sc$).*", "shortcuts"),
    ("report_bi_standard", "src/fabric/report-bi-standard", ["SemanticModel", "Report"],
     # Only sm_fuel is kit-owned. Reports built in the service (rpt_fuel_overview in D7, rpt_fuel_overview_backup)
     # are NOT in the repository, so they must never be unpublished as orphans by a redeploy (D9).
     r"^(?!sm_fuel$).*", "always"),
    ("report_engine", "src/fabric/report-engine", ["Notebook", "DataPipeline"],
     r"^(?!(pl_gold_|nb_refresh_sql_endpoint$|nb_migrate_control_tables$)).*", "always"),
    ("ingestion_engine", "src/fabric/demo-ingestion", ["Lakehouse", "Notebook"],
     r"^(?!(lh_silver$|nb_seed_silver_fuel$|lh_bronze$|nb_seed_bronze_fuel$)).*", "demo"),
    ("ingestion_engine", "src/fabric/ingestion-writeback", ["Notebook", "DataPipeline"],
     r"^(?!(nb_writeback_bronze_to_sql$|nb_d10_demo_driver$|pl_writeback$|pl_writeback_copy$)).*", "writeback"),
]
GUID_PLACEHOLDER = re.compile(r'"<[A-Z0-9_]+>"')


def check_parameter_file(folder: pathlib.Path, env: str) -> list[str]:
    """Fail fast when the parameter file still has <PLACEHOLDER> values for the target env."""
    param = folder / "parameter.yml"
    if not param.exists():
        return [f"{param} missing - run deploy/cicd/generate_parameter_files.py"]
    problems = []
    for line in param.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if stripped.startswith(f"{env}:") and GUID_PLACEHOLDER.search(stripped):
            problems.append(f"{param.relative_to(KIT_ROOT)}: {stripped}")
    return problems


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA", "PROD"])
    ap.add_argument("--include-demo", action="store_true", help="also deploy src/fabric/demo-ingestion (demo tenant)")
    ap.add_argument("--with-shortcuts", action="store_true",
                    help="also publish lh_silver_sc with shortcuts (enable_shortcut_publish). Default: bootstrap manages shortcuts")
    ap.add_argument("--skip-writeback", action="store_true", help="do not deploy src/fabric/ingestion-writeback")
    ap.add_argument("--no-unpublish", action="store_true", help="skip unpublish_all_orphan_items")
    ap.add_argument("--only", help="comma list of workspace keys to deploy")
    ap.add_argument("--credential", choices=["cli", "default"], default="cli",
                    help="cli = AzureCliCredential (after azure/login OIDC in CI), default = DefaultAzureCredential")
    args = ap.parse_args()

    cfg = load_config()
    ecfg = env_cfg(cfg, args.env)
    wb = writeback_cfg(cfg, args.env)
    only = {k.strip() for k in args.only.split(",")} if args.only else None

    plan = []
    for key, folder, types, protect, mode in FOLDERS:
        if only and key not in only:
            continue
        if mode == "shortcuts" and not args.with_shortcuts:
            continue
        if mode == "demo" and not (args.include_demo and ecfg.get("create_ingestion_engine")):
            continue
        if mode == "writeback" and (args.skip_writeback or not wb["enabled"]):
            continue
        # publish exclusions: the on-premises Copy template needs a gateway connection id
        publish_exclude = None
        if mode == "writeback" and is_placeholder(wb["connections"].get("onprem_sql_gateway")):
            publish_exclude = r"^pl_writeback_copy$"
            print("pl_writeback_copy not published (writeback.connections.onprem_sql_gateway not set)")
        plan.append((key, KIT_ROOT / folder, types, protect, publish_exclude))

    problems = [p for _, folder, _, _, _ in plan for p in check_parameter_file(folder, args.env)]
    if problems:
        print(f"Unresolved placeholders for {args.env} - fill config/environments.yml and re-run "
              "deploy/cicd/generate_parameter_files.py:")
        for p in problems:
            print(f"  {p}")
        return 2

    from azure.identity import AzureCliCredential, DefaultAzureCredential
    from fabric_cicd import (FabricWorkspace, append_feature_flag, publish_all_items,
                             unpublish_all_orphan_items)

    # cli is the default: DefaultAzureCredential fails first on Azure Arc-enabled laptops (managed-identity probe)
    credential = AzureCliCredential(process_timeout=60) if args.credential == "cli" else DefaultAzureCredential()
    if args.with_shortcuts:
        append_feature_flag("enable_shortcut_publish")

    resolved = {}
    if resolved_path(args.env).exists():
        resolved = json.loads(resolved_path(args.env).read_text(encoding="utf-8")).get("workspaces", {})

    for key, folder, types, protect, publish_exclude in plan:
        name = workspace_name(cfg, key, args.env)
        ws_id = (resolved.get(key) or {}).get("id")
        print(f"\n=== {args.env}: {name} ({ws_id or 'by name'})  <-  {folder.relative_to(KIT_ROOT)}  types={types}")
        target_args = dict(environment=args.env, repository_directory=str(folder),
                           item_type_in_scope=types, token_credential=credential)
        # Prefer the id written by bootstrap; fall back to the display name.
        target = FabricWorkspace(workspace_id=ws_id, **target_args) if ws_id else FabricWorkspace(workspace_name=name, **target_args)
        if publish_exclude:
            publish_all_items(target, item_name_exclude_regex=publish_exclude)
        else:
            publish_all_items(target)
        if not args.no_unpublish:
            unpublish_all_orphan_items(target, item_name_exclude_regex=protect)
    print("\nDone. Post-deploy manual steps on first deployment: bind/verify connections, assign the ClientScope role members;"
          " writeback: set the pl_writeback Notebook activity connection (workspace identity) and run"
          " deploy/cicd/set_writeback_schedule.py (schedule created disabled).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
