#!/usr/bin/env python3
"""
D10 prepare - one command that brings DEV or QA to the "ready for D10" state (idempotent; safe to re-run).

  python demos/D10/d10_prepare.py --env DEV --dry-run                 # print the plan, execute nothing
  python demos/D10/d10_prepare.py --env DEV                           # asks for confirmation (resets demo data)
  python demos/D10/d10_prepare.py --env QA --yes                      # unattended
  python demos/D10/d10_prepare.py --env DEV --target azure_sql --yes  # Azure SQL Hyperscale target (config must say so)
  python demos/D10/d10_prepare.py --env DEV --from seed --yes         # resume at a step after a failure
  python demos/D10/d10_prepare.py --env DEV --skip-bootstrap --skip-items --no-build --yes

Steps (each can be skipped with --skip-<step>):
   1 bootstrap     Fabric shells (lh_bronze, sqldb_writeback), INGESTION-ENGINE workspace identity + roles, resolved ids
   2 hyperscale    azure_sql only: deploy/azure/deploy_writeback_hyperscale.sh (Bicep, Entra-only, auto-pause off)
   3 params        regenerate the fabric-cicd parameter files from config/environments.yml
   4 dacpac        publish the sqldb_writeback dacpac to the configured target (deploy/sql/deploy_sql.*)
   5 grants        workspace identity user + grants (src/writeback-db/post-deploy/grant_writeback_identity.sql)
   6 items         deploy demo-ingestion + ingestion-writeback items (deploy/cicd/deploy_items.py, fabric-cicd)
   7 seed          nb_seed_bronze_fuel batch=reset, then batch=1, through the Fabric Job Scheduler REST API (waits)
   8 reset-target  src/writeback-db/seed/reset_writeback_demo.sql: empty wb tables, watermark -1
   9 schedule      pl_writeback schedule disabled (deploy/cicd/set_writeback_schedule.py --disable)
  10 preflight     demos/D10/d10_preflight.py (exit code 1 on any RED)

Prerequisites: config/environments.yml filled for the environment, az login (or OIDC), Python 3.11 +
deploy/requirements.txt, ODBC Driver 18, bash (or PowerShell 7 on Windows), .NET 8 SDK + SqlPackage (unless --no-build
with a prebuilt dacpac in src/writeback-db/bin/Release), Azure CLI (+ Bicep) for azure_sql.
"""
from __future__ import annotations

import argparse
import os
import pathlib
import shlex
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass, field
from typing import Callable

KIT = pathlib.Path(__file__).resolve().parents[2]
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(KIT / "deploy"))
from common.kitconfig import is_placeholder, load_config, load_resolved, resolved_path, writeback_cfg  # noqa: E402

PY = sys.executable or "python"
STEP_NAMES = ["bootstrap", "hyperscale", "params", "dacpac", "grants", "items", "seed", "reset-target", "schedule", "preflight"]


class StepFailed(RuntimeError):
    pass


@dataclass
class Step:
    name: str
    title: str
    command: list[str] | None = None            # subprocess (run from the kit root)
    action: Callable[[], None] | None = None     # in-process
    display: str = ""                            # what --dry-run prints for in-process steps
    skip_reason: str = ""
    tools: list[str] = field(default_factory=list)


def show(cmd: list[str]) -> str:
    return " ".join(["python" if c == PY else shlex.quote(c) for c in cmd])


def use_pwsh(shell: str) -> bool:
    return shell == "pwsh" or (shell == "auto" and os.name == "nt")


def run_cmd(cmd: list[str]) -> None:
    print(f"$ {show(cmd)}", flush=True)
    rc = subprocess.run(cmd, cwd=KIT).returncode
    if rc:
        raise StepFailed(f"exit code {rc}")


# ------------------------------------------------------------------------------ in-process steps (shared with d10_reset)
def seed_bronze(env: str, batches=("reset", "1"), timeout: int = 1800) -> None:
    from common.fabric_jobs import FabricApi
    from common.fabric_sql import get_credential
    cfg = load_config()
    api = FabricApi(get_credential())
    ws = api.workspace_id(cfg, env)
    nb = api.item_id(ws, "Notebook", "nb_seed_bronze_fuel")
    for batch in batches:
        t0 = time.time()
        print(f"  nb_seed_bronze_fuel batch={batch}: submitted (Spark session start can take a few minutes)", flush=True)
        job = api.run_notebook(ws, nb, {"batch": batch}, timeout,
                               on_poll=lambda j: print(f"    ... {j.get('status')} ({time.time() - t0:.0f}s)", flush=True))
        status = job.get("status")
        print(f"  nb_seed_bronze_fuel batch={batch}: {status} in {time.time() - t0:.0f}s {job.get('exitValue') or ''}")
        if status != "Completed":
            raise StepFailed(f"nb_seed_bronze_fuel batch={batch} {status}: {(job.get('failureReason') or {}).get('message', '')}")


def grants_command(env: str, cfg: dict, dry_run: bool) -> list[str]:
    wb = writeback_cfg(cfg, env)
    app_id = ""
    if resolved_path(env).exists():
        app_id = (((load_resolved(env).get("workspaces") or {}).get("ingestion_engine") or {}).get("identity") or {}).get("applicationId") or ""
    mode = os.environ.get("WB_CREATE_USER_MODE", "")
    if not mode:
        if dry_run:
            mode = "<auto: sid as service principal, external_provider as user>"
        else:
            acct = subprocess.run(["az", "account", "show", "--query", "user.type", "-o", "tsv"],
                                  capture_output=True, text=True).stdout.strip()
            mode = "sid" if acct == "servicePrincipal" else "external_provider"
    if dry_run and not app_id:
        app_id = "<from config/resolved.<ENV>.json after bootstrap>"
    return [PY, "deploy/sql/run_sql.py", "--env", env, "--target", "sqldb_writeback",
            "--file", "src/writeback-db/post-deploy/grant_writeback_identity.sql",
            "--var", f"IdentityName={wb['identity_name']}", "--var", f"IdentityAppId={app_id}",
            "--var", f"CreateUserMode={mode}", "--var", f"ExtraPrincipalName={wb['extra_principal_name'] or ''}"]


def reset_target_command(env: str) -> list[str]:
    return [PY, "deploy/sql/run_sql.py", "--env", env, "--target", "sqldb_writeback",
            "--file", "src/writeback-db/seed/reset_writeback_demo.sql"]


def preflight_command(env: str, target: str) -> list[str]:
    return [PY, "demos/D10/d10_preflight.py", "--env", env, "--target", target]


# ------------------------------------------------------------------------------ plan
def build_plan(args, cfg: dict) -> list[Step]:
    env, target = args.env, args.target
    wb = writeback_cfg(cfg, env)
    if use_pwsh(args.shell):
        dacpac = ["pwsh", "-NoProfile", "-File", "deploy/sql/deploy_sql.ps1", "-Env", env, "-Target", "sqldb_writeback",
                  "-SkipWritebackGrants"] + (["-SkipBuild"] if args.no_build else []) + ["-Python", PY]
        dacpac_tools = ["pwsh", "sqlpackage", "az"] + ([] if args.no_build else ["dotnet"])
    else:
        dacpac = ["bash", "deploy/sql/deploy_sql.sh", env, "--target", "sqldb_writeback", "--skip-writeback-grants"] + \
                 (["--skip-build"] if args.no_build else [])
        dacpac_tools = ["bash", "sqlpackage", "az"] + ([] if args.no_build else ["dotnet"])

    def check_azure_config() -> None:
        bad = [k for k in ("server", "database") if str(wb[k]) == "auto" or is_placeholder(str(wb[k]))]
        if target == "azure_sql" and bad:
            raise StepFailed(f"environments.{env}.writeback.{bad} must hold the Azure SQL values printed by the hyperscale step "
                             f"(and target_kind: azure_sql); edit config/environments.yml, then resume with --from params")
        run_cmd([PY, "deploy/cicd/generate_parameter_files.py"])

    plan = [
        Step("bootstrap", "Fabric shells + INGESTION-ENGINE identity/roles + resolved ids (idempotent)",
             command=[PY, "deploy/bootstrap/bootstrap_fabric.py", "--env", env, "--steps", "workspaces,identities,roles,items,resolve"]),
        Step("hyperscale", "Azure SQL Hyperscale server + sqldb_writeback (Bicep, Entra-only)",
             command=["bash", "deploy/azure/deploy_writeback_hyperscale.sh", env], tools=["bash", "az"],
             skip_reason="" if target == "azure_sql" else "target is fabric_sqldb (Fabric SQL database shell comes from bootstrap)"),
        Step("params", "regenerate fabric-cicd parameter files from config", action=check_azure_config,
             display=show([PY, "deploy/cicd/generate_parameter_files.py"]) + (
                 "   (+ check writeback.server/database are set for azure_sql)" if target == "azure_sql" else "")),
        Step("dacpac", f"publish the sqldb_writeback dacpac ({target})", command=dacpac, tools=dacpac_tools),
        Step("grants", "workspace identity user + grants", command=grants_command(env, cfg, args.dry_run), tools=["az"]),
        Step("items", "deploy demo-ingestion + ingestion-writeback items (fabric-cicd)",
             command=[PY, "deploy/cicd/deploy_items.py", "--env", env, "--only", "ingestion_engine", "--include-demo"]),
        Step("seed", "Bronze: nb_seed_bronze_fuel batch=reset, then batch=1 (waits for both jobs)",
             action=lambda: seed_bronze(env, ("reset", "1"), args.timeout),
             display="Fabric Job Scheduler: POST .../items/<nb_seed_bronze_fuel>/jobs/instances?jobType=RunNotebook "
                     "{batch: reset} -> wait Completed; then {batch: 1} -> wait Completed"),
        Step("reset-target", "target: empty wb tables, watermark -1", command=reset_target_command(env)),
        Step("schedule", "pl_writeback schedule disabled",
             command=[PY, "deploy/cicd/set_writeback_schedule.py", "--env", env, "--disable"]),
        Step("preflight", "green/red readiness checks", command=preflight_command(env, target)),
    ]
    start = STEP_NAMES.index(args.from_step) if args.from_step else 0
    for i, step in enumerate(plan):
        if not step.skip_reason and i < start:
            step.skip_reason = f"--from {args.from_step}"
        if not step.skip_reason and getattr(args, "skip_" + step.name.replace("-", "_")):
            step.skip_reason = f"--skip-{step.name}"
    return plan


def prechecks(args, cfg: dict, plan: list[Step]) -> list[tuple[str, str]]:
    """(level, message): level ERROR stops a real run; WARN is informational."""
    env = args.env
    out: list[tuple[str, str]] = []
    try:
        wb = writeback_cfg(cfg, env)
    except Exception as exc:  # noqa: BLE001
        return [("ERROR", f"writeback config invalid: {exc}")]
    out.append(("OK" if wb["enabled"] else "ERROR", f"environments.{env}.writeback.enabled = {wb['enabled']}"))
    if wb["target_kind"] == args.target:
        out.append(("OK", f"--target {args.target} matches environments.{env}.writeback.target_kind"))
    else:
        out.append(("ERROR", f"--target {args.target} but environments.{env}.writeback.target_kind = {wb['target_kind']} - "
                             "change the config (source of truth for pipeline defaults) or the flag"))
    if args.target == "azure_sql":
        bad = [k for k in ("server", "database") if str(wb[k]) == "auto" or is_placeholder(str(wb[k]))]
        if bad:
            out.append(("WARN", f"writeback.{bad} not set yet: the run stops after the hyperscale step and prints the values"))
    for name, conn in wb["connections"].items():
        if is_placeholder(str(conn or "")):
            out.append(("OK", f"optional connection {name} not set (does not block D10)"))
    if not resolved_path(env).exists():
        out.append(("WARN", f"config/resolved.{env}.json missing - written by step bootstrap"))
    needed = sorted({t for s in plan if not s.skip_reason for t in s.tools})
    for tool in needed:
        if not shutil.which(tool):
            out.append(("WARN", f"tool not on PATH: {tool}"))
    if not args.dry_run and not shutil.which("az"):
        out.append(("WARN", "Azure CLI not found: DefaultAzureCredential needs another sign-in method"))
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA"])
    ap.add_argument("--target", choices=["fabric_sqldb", "azure_sql"], default="fabric_sqldb")
    ap.add_argument("--dry-run", action="store_true", help="print the checks and the plan, execute nothing")
    ap.add_argument("--yes", action="store_true", help="do not ask for confirmation (the run resets the D10 demo data)")
    ap.add_argument("--from", dest="from_step", choices=STEP_NAMES, help="start at this step (resume after a failure)")
    ap.add_argument("--no-build", action="store_true", help="use the prebuilt dacpac (no dotnet build)")
    ap.add_argument("--shell", choices=["auto", "bash", "pwsh"], default="auto", help="deploy_sql.sh (bash) or deploy_sql.ps1 (pwsh)")
    ap.add_argument("--timeout", type=int, default=1800, help="seconds per notebook job")
    for name in STEP_NAMES:
        ap.add_argument(f"--skip-{name}", action="store_true", help=f"skip step {name}")
    args = ap.parse_args(argv)

    cfg = load_config()
    plan = build_plan(args, cfg)
    checks = prechecks(args, cfg, plan)
    mode = "DRY RUN (nothing is executed)" if args.dry_run else "RUN"
    print(f"D10 prepare - {args.env} - target {args.target} - {mode}")
    print("\nChecks")
    for level, msg in checks:
        print(f"  {level:<5} {msg}")
    print("\nPlan")
    for i, s in enumerate(plan, 1):
        what = s.display or (show(s.command) if s.command else "")
        if s.skip_reason:
            print(f"  {i:>2}/{len(plan)}  {s.name:<13} SKIP  {s.skip_reason}")
        else:
            print(f"  {i:>2}/{len(plan)}  {s.name:<13} RUN   {s.title}\n{'':>23}{what}")
    if args.dry_run:
        print("\nDry run only. Re-run without --dry-run to execute (add --yes for unattended runs).")
        return 0
    if any(level == "ERROR" for level, _ in checks):
        print("\nStopped: fix the ERROR checks above.")
        return 2
    if not args.yes:
        if not sys.stdin.isatty():
            print("\nStopped: this resets the D10 demo data; pass --yes for unattended runs.")
            return 2
        if input(f"\nThis resets the D10 demo data in {args.env} (lh_bronze + writeback target). Type {args.env} to continue: ").strip() != args.env:
            print("Aborted.")
            return 2

    t_all = time.time()
    for i, s in enumerate(plan, 1):
        if s.skip_reason:
            continue
        print(f"\n== [{i}/{len(plan)}] {s.name}: {s.title} ==", flush=True)
        t0 = time.time()
        try:
            if s.name == "grants":
                s.command = grants_command(args.env, load_config(), dry_run=False)   # app id from the fresh resolved ids
            if s.action:
                s.action()
            else:
                run_cmd(s.command)
        except (StepFailed, Exception) as exc:  # noqa: BLE001
            print(f"\nFAILED at step '{s.name}': {exc}")
            if s.name == "preflight":
                print("Environment prepared, but the preflight found RED checks (see above). Fix them and run:\n"
                      f"  python demos/D10/d10_preflight.py --env {args.env} --target {args.target}")
            else:
                print(f"Resume after fixing: python demos/D10/d10_prepare.py --env {args.env} --target {args.target} "
                      f"--from {s.name} --yes")
            return 1
        print(f"   {s.name} done in {time.time() - t0:.0f}s")
    print(f"\nREADY for D10 in {args.env} ({time.time() - t_all:.0f}s). Live order: demos/D10/README.md")
    return 0


if __name__ == "__main__":
    sys.exit(main())
