"""Shared, secret-free configuration helpers for the Wheels Fuel E2E kit (illustrative)."""
from __future__ import annotations

import json
import pathlib
from typing import Any

import yaml

KIT_ROOT = pathlib.Path(__file__).resolve().parents[2]
CONFIG_PATH = KIT_ROOT / "config" / "environments.yml"
ENVS = ("DEV", "QA", "PROD")


def load_config(path: pathlib.Path | None = None) -> dict[str, Any]:
    with open(path or CONFIG_PATH, encoding="utf-8") as fh:
        return yaml.safe_load(fh)


def env_cfg(cfg: dict[str, Any], env: str) -> dict[str, Any]:
    env = env.upper()
    if env not in cfg["environments"]:
        raise KeyError(f"Environment {env} not found in config/environments.yml")
    return cfg["environments"][env]


def workspace_name(cfg: dict[str, Any], key: str, env: str) -> str:
    template = cfg["workspaces"][key]["template"]
    return template.format(prefix=cfg["kit"].get("demo_prefix") or "", env=env.upper())


def is_placeholder(value: Any) -> bool:
    if value is None:
        return True
    if isinstance(value, str):
        v = value.strip()
        return v == "" or (v.startswith("<") and v.endswith(">"))
    return False


def resolved_path(env: str) -> pathlib.Path:
    return KIT_ROOT / "config" / f"resolved.{env.upper()}.json"


def load_resolved(env: str) -> dict[str, Any]:
    path = resolved_path(env)
    if not path.exists():
        raise FileNotFoundError(
            f"{path} not found. Run: python deploy/bootstrap/bootstrap_fabric.py --env {env.upper()} "
            "(or --resolve-only) first.")
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


WRITEBACK_DEFAULTS: dict[str, Any] = {
    "enabled": False,
    "target_kind": "fabric_sqldb",
    "server": "auto",
    "database": "auto",
    "identity_name": "",
    "extra_principal_name": "",
    "schedule_interval_minutes": 60,
    "connections": {"notebook_workspace_identity": "", "onprem_sql_gateway": ""},
    "azure_sql": {},
}


def writeback_cfg(cfg: dict[str, Any], env: str) -> dict[str, Any]:
    """environments.<ENV>.writeback merged over defaults (missing block = writeback disabled)."""
    raw = env_cfg(cfg, env).get("writeback") or {}
    out = {**WRITEBACK_DEFAULTS, **raw}
    out["connections"] = {**WRITEBACK_DEFAULTS["connections"], **(raw.get("connections") or {})}
    out["azure_sql"] = dict(raw.get("azure_sql") or {})
    if out["target_kind"] not in ("fabric_sqldb", "azure_sql"):
        raise ValueError(f"writeback.target_kind for {env} must be fabric_sqldb or azure_sql")
    if not out["identity_name"]:
        out["identity_name"] = workspace_name(cfg, "ingestion_engine", env)
    return out


def writeback_endpoint(cfg: dict[str, Any], env: str) -> tuple[str, str, str]:
    """(target_kind, server, database) of the writeback database for one environment.

    Config values win; 'auto' (or a placeholder) falls back to config/resolved.<ENV>.json: items.sqldb_writeback
    (SQL database in Fabric, written by bootstrap) or items.sqldb_writeback_azure (written by
    deploy/azure/deploy_writeback_hyperscale.sh)."""
    wb = writeback_cfg(cfg, env)
    kind, server, database = wb["target_kind"], str(wb["server"]), str(wb["database"])
    if server in ("", "auto") or is_placeholder(server) or database in ("", "auto") or is_placeholder(database):
        key = "sqldb_writeback" if kind == "fabric_sqldb" else "sqldb_writeback_azure"
        item = (load_resolved(env).get("items") or {}).get(key) or {}
        if server in ("", "auto") or is_placeholder(server):
            server = item.get("server") or ""
        if database in ("", "auto") or is_placeholder(database):
            database = item.get("database") or ""
    if not server or not database:
        raise ValueError(f"writeback server/database unknown for {env}: fill environments.{env}.writeback.server/database "
                         "or run bootstrap (fabric_sqldb) / deploy/azure/deploy_writeback_hyperscale.sh (azure_sql)")
    return kind, server, database
