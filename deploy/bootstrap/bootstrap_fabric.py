#!/usr/bin/env python3
"""
Idempotent Fabric bootstrap for the Wheels Fuel E2E kit (illustrative; validate in DEV first).

Creates / reconciles, for one environment:
  * workspaces of the tiered design (capacity assignment included)
  * workspace identities (REPORT-ENGINE, REPORT-BI-STANDARD, ...)
  * role assignments from config/environments.yml -> role_matrix
  * items: lh_silver (demo tenant only), lh_silver_sc, wh_gold, sqldb_control
  * writeback items: lh_bronze (demo tenant only) and, when environments.<ENV>.writeback.target_kind is
    fabric_sqldb, the SQL database shell sqldb_writeback in INGESTION-ENGINE (schema ships as a dacpac)
  * read-only table shortcuts lh_silver_sc/Tables/<schema>/<t> -> lh_silver/Tables/<schema>/<t>
and writes config/resolved.<ENV>.json (IDs, SQL endpoints) used by every later step.

Usage
  python deploy/bootstrap/bootstrap_fabric.py --env DEV --dry-run      # read-only: show the plan
  python deploy/bootstrap/bootstrap_fabric.py --env DEV                # apply
  python deploy/bootstrap/bootstrap_fabric.py --env DEV --steps items,shortcuts,resolve   # after the Silver seed
  python deploy/bootstrap/bootstrap_fabric.py --env QA --resolve-only  # CI: only (re)write resolved.QA.json
  python deploy/bootstrap/bootstrap_fabric.py --env DEV --count-items  # 1,000-item limit check
  python deploy/bootstrap/bootstrap_fabric.py --env DEV --offline      # no API calls, print plan from config

Auth: Azure CLI sign-in by default (az login / azure/login OIDC); KIT_CREDENTIAL=default switches to DefaultAzureCredential (managed identity, workload identity
federation in CI, or AZURE_CLIENT_ID/AZURE_TENANT_ID/AZURE_CLIENT_SECRET env vars).
REST endpoints used (Fabric REST v1): POST /workspaces, POST /workspaces/{id}/assignToCapacity,
GET|POST|PATCH /workspaces/{id}/roleAssignments, POST /workspaces/{id}/provisionIdentity,
GET|POST /workspaces/{id}/lakehouses|warehouses|sqlDatabases, GET /workspaces/{id}/items,
POST /workspaces/{id}/items/{lakehouseId}/shortcuts?shortcutConflictPolicy=CreateOrOverwrite.
Long-running operations (202 + Location + Retry-After) are polled to completion.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import logging
import pathlib
import sys
import time
from typing import Any

import requests

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from common.kitconfig import (KIT_ROOT, env_cfg, is_placeholder, load_config,  # noqa: E402
                              resolved_path, workspace_name, writeback_cfg)

API = "https://api.fabric.microsoft.com/v1"
SCOPE = "https://api.fabric.microsoft.com/.default"
LOG = logging.getLogger("bootstrap")
ALL_STEPS = ("workspaces", "identities", "roles", "items", "shortcuts", "resolve")


class FabricClient:
    """Thin Fabric REST client: token refresh, 429 handling, LRO polling, paging."""

    def __init__(self, credential, dry_run: bool):
        self.credential = credential
        self.dry_run = dry_run
        self._token = None
        self._expires = 0

    def _headers(self) -> dict[str, str]:
        if not self._token or time.time() > self._expires - 120:
            tok = self.credential.get_token(SCOPE)
            self._token, self._expires = tok.token, tok.expires_on
        return {"Authorization": f"Bearer {self._token}", "Content-Type": "application/json"}

    def request(self, method: str, path: str, body: Any = None, params: dict | None = None,
                write: bool = False, ok=(200, 201, 202)) -> Any:
        url = path if path.startswith("http") else f"{API}/{path.lstrip('/')}"
        if write and self.dry_run:
            LOG.info("DRY-RUN %s %s %s", method, url, json.dumps(body) if body else "")
            return None
        for attempt in range(8):
            resp = requests.request(method, url, headers=self._headers(), json=body, params=params, timeout=120)
            if resp.status_code == 429:
                wait = int(resp.headers.get("Retry-After", "10"))
                LOG.warning("429 throttled, waiting %ss", wait)
                time.sleep(wait)
                continue
            break
        if resp.status_code not in ok:
            raise RuntimeError(f"{method} {url} -> HTTP {resp.status_code}: {resp.text[:2000]}")
        if resp.status_code == 202:
            return self._wait_lro(resp)
        return resp.json() if resp.content else None

    def _wait_lro(self, resp: requests.Response, timeout_s: int = 1800) -> Any:
        op_url = resp.headers.get("Location")
        if not op_url:
            return None
        retry = int(resp.headers.get("Retry-After", "5"))
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            time.sleep(retry)
            r = requests.get(op_url, headers=self._headers(), timeout=60)
            if r.status_code == 429:
                retry = int(r.headers.get("Retry-After", "10"))
                continue
            r.raise_for_status()
            body = r.json() if r.content else {}
            status = body.get("status")
            if status == "Succeeded":
                res = requests.get(op_url.rstrip("/") + "/result", headers=self._headers(), timeout=60)
                return res.json() if res.status_code == 200 and res.content else body
            if status in ("Failed", "Cancelled"):
                raise RuntimeError(f"Long-running operation {status}: {json.dumps(body)[:2000]}")
            retry = int(r.headers.get("Retry-After", str(retry)))
        raise TimeoutError(f"Operation {op_url} did not complete in {timeout_s}s")

    def list_all(self, path: str) -> list[dict]:
        items, url, params = [], f"{API}/{path.lstrip('/')}", None
        while url:
            body = self.request("GET", url, params=params) or {}
            items.extend(body.get("value", []))
            url = body.get("continuationUri")
            params = None
        return items


class Bootstrap:
    def __init__(self, cfg: dict, env: str, client: FabricClient | None, offline: bool):
        self.cfg, self.env, self.client, self.offline = cfg, env.upper(), client, offline
        self.ecfg = env_cfg(cfg, env)
        self.wb = writeback_cfg(cfg, env)
        self.state: dict[str, Any] = {"env": self.env, "workspaces": {}, "items": {}, "warnings": []}

    # ------------------------------------------------------------------ helpers
    def managed_workspace_keys(self) -> list[str]:
        keys = []
        for key, ws in self.cfg["workspaces"].items():
            managed = ws.get("managed_by_kit")
            if managed is True or (managed == "demo_only" and self.ecfg.get("create_ingestion_engine")):
                keys.append(key)
        return keys

    def capacity_for(self, key: str) -> str:
        ws = self.cfg["workspaces"][key]
        cap = self.ecfg.get("regulated_capacity_id") if ws.get("regulated") else None
        return cap if cap and not is_placeholder(cap) else self.ecfg["capacity_id"]

    def warn(self, msg: str) -> None:
        LOG.warning(msg)
        self.state["warnings"].append(msg)

    def find_workspace(self, name: str) -> dict | None:
        return next((w for w in self.client.list_all("workspaces") if w.get("displayName") == name), None)

    # ------------------------------------------------------------------ steps
    def step_workspaces(self) -> None:
        for key in self.cfg["workspaces"]:
            name = workspace_name(self.cfg, key, self.env)
            entry = {"name": name, "id": None, "managed": key in self.managed_workspace_keys()}
            self.state["workspaces"][key] = entry
            if self.offline:
                LOG.info("PLAN workspace %-24s %s (managed=%s)", key, name, entry["managed"])
                continue
            ws = self.find_workspace(name)
            if ws is None and entry["managed"]:
                cap = self.capacity_for(key)
                if is_placeholder(cap):
                    raise ValueError(f"capacity_id for {self.env} is a placeholder - fill config/environments.yml")
                LOG.info("Creating workspace %s", name)
                ws = self.client.request("POST", "workspaces", {"displayName": name, "capacityId": cap,
                                         "description": "Wheels Fuel E2E kit (illustrative). Managed by bootstrap_fabric.py"},
                                         write=True)
            elif (ws is not None and entry["managed"] and not is_placeholder(self.capacity_for(key))
                  and (ws.get("capacityId") or "").lower() != self.capacity_for(key).lower()):
                LOG.info("Assigning %s to capacity %s", name, self.capacity_for(key))
                self.client.request("POST", f"workspaces/{ws['id']}/assignToCapacity",
                                    {"capacityId": self.capacity_for(key)}, write=True)
            if ws is None and not entry["managed"]:
                self.warn(f"Workspace {name} ({key}) not found and not managed by the kit (expected to exist).")
            entry["id"] = ws.get("id") if ws else None
            LOG.info("workspace %-24s %-45s %s", key, name, entry["id"])

    def step_identities(self) -> None:
        needed = {p.split(":", 1)[1] for rules in self.cfg["role_matrix"].values() for r in rules
                  for p in [r["principal"]] if p.startswith("wsid:")}
        for key in sorted(needed):
            ws = self.state["workspaces"].get(key, {})
            if self.offline or not ws.get("id"):
                LOG.info("PLAN workspace identity for %s", key)
                continue
            info = self.client.request("GET", f"workspaces/{ws['id']}") or {}
            ident = info.get("workspaceIdentity")
            if not ident:
                LOG.info("Provisioning workspace identity for %s", ws["name"])
                ident = self.client.request("POST", f"workspaces/{ws['id']}/provisionIdentity", write=True)
            ws["identity"] = ident
            LOG.info("identity %-24s %s", key, (ident or {}).get("servicePrincipalId"))

    def resolve_principal(self, ref: str) -> tuple[str | None, str]:
        kind, _, name = ref.partition(":")
        if kind == "group":
            return self.ecfg["groups"][name]["object_id"], "Group"
        if kind == "sp":
            return self.ecfg["deployment_sp"]["object_id"], "ServicePrincipal"
        if kind == "wsid":
            ident = self.state["workspaces"].get(name, {}).get("identity") or {}
            return ident.get("servicePrincipalId"), "ServicePrincipal"
        raise ValueError(f"Unknown principal reference {ref}")

    def step_roles(self) -> None:
        for key, rules in self.cfg["role_matrix"].items():
            ws = self.state["workspaces"].get(key, {})
            existing = {}
            if not self.offline and ws.get("id"):
                existing = {ra["principal"]["id"]: ra for ra in self.client.list_all(f"workspaces/{ws['id']}/roleAssignments")}
            for rule in rules:
                role = rule["role"].replace("{engineer_role}", self.ecfg.get("engineer_role", "Contributor"))
                pid, ptype = self.resolve_principal(rule["principal"])
                if self.offline or not ws.get("id"):
                    LOG.info("PLAN role %-12s %-28s on %s", role, rule["principal"], ws.get("name", key))
                    continue
                if is_placeholder(pid):
                    self.warn(f"Skip role {role} for {rule['principal']} on {ws['name']}: principal id is a placeholder/unknown.")
                    continue
                current = existing.get(pid)
                if current and current.get("role") == role:
                    continue
                if current:
                    LOG.info("Updating role %s -> %s on %s", rule["principal"], role, ws["name"])
                    self.client.request("PATCH", f"workspaces/{ws['id']}/roleAssignments/{current['id']}", {"role": role}, write=True)
                else:
                    LOG.info("Adding role %s as %s on %s", rule["principal"], role, ws["name"])
                    self.client.request("POST", f"workspaces/{ws['id']}/roleAssignments",
                                        {"principal": {"id": pid, "type": ptype}, "role": role}, write=True)

    def get_or_create(self, ws_key: str, collection: str, name: str, payload: dict) -> dict | None:
        ws = self.state["workspaces"].get(ws_key, {})
        if self.offline or not ws.get("id"):
            LOG.info("PLAN %s %s in %s", collection, name, ws.get("name", ws_key))
            return None
        found = next((i for i in self.client.list_all(f"workspaces/{ws['id']}/{collection}") if i.get("displayName") == name), None)
        if found:
            return found
        LOG.info("Creating %s %s in %s", collection, name, ws["name"])
        created = self.client.request("POST", f"workspaces/{ws['id']}/{collection}", {"displayName": name, **payload}, write=True)
        if created and not created.get("id"):  # some LRO results omit the body: look it up again
            created = next((i for i in self.client.list_all(f"workspaces/{ws['id']}/{collection}") if i.get("displayName") == name), None)
        return created

    def step_items(self) -> None:
        schemas = bool(self.cfg["kit"].get("silver_schema_enabled", True))
        lh_payload = {"creationPayload": {"enableSchemas": True}} if schemas else {}
        plan = [("lh_silver", "ingestion_engine", "lakehouses", lh_payload, True),
                ("lh_silver_sc", "report_data_standard", "lakehouses", lh_payload, False),
                ("wh_gold", "report_data_standard", "warehouses", {}, False),
                ("sqldb_control", "report_engine", "sqlDatabases", {}, False)]
        if self.wb["enabled"]:
            plan.append(("lh_bronze", "ingestion_engine", "lakehouses", {"creationPayload": {"enableSchemas": True}}, True))
            if self.wb["target_kind"] == "fabric_sqldb":
                plan.append(("sqldb_writeback", "ingestion_engine", "sqlDatabases", {}, False))
        for name, ws_key, coll, payload, demo_only in plan:
            if demo_only and not self.ecfg.get("create_ingestion_engine"):
                continue
            item = self.get_or_create(ws_key, coll, name, payload)
            self.state["items"][name] = {"workspace": ws_key, "id": item.get("id") if item else None, "type": coll}

    def step_shortcuts(self) -> None:
        schema = self.cfg["kit"].get("silver_schema", "dbo")
        schemas = bool(self.cfg["kit"].get("silver_schema_enabled", True))
        src_ws = self.state["workspaces"].get("ingestion_engine", {}).get("id")
        src_lh = self.state["items"].get("lh_silver", {}).get("id")
        dst_ws = self.state["workspaces"].get("report_data_standard", {}).get("id")
        dst_lh = self.state["items"].get("lh_silver_sc", {}).get("id")
        if not self.offline and (not src_lh and src_ws):
            found = next((i for i in self.client.list_all(f"workspaces/{src_ws}/lakehouses") if i["displayName"] == "lh_silver"), None)
            src_lh = found["id"] if found else None
            self.state["items"].setdefault("lh_silver", {"workspace": "ingestion_engine", "type": "lakehouses"})["id"] = src_lh
        if not self.offline and (not dst_lh and dst_ws):  # --steps shortcuts without the items step: look lh_silver_sc up
            found = next((i for i in self.client.list_all(f"workspaces/{dst_ws}/lakehouses") if i["displayName"] == "lh_silver_sc"), None)
            dst_lh = found["id"] if found else None
            self.state["items"].setdefault("lh_silver_sc", {"workspace": "report_data_standard", "type": "lakehouses"})["id"] = dst_lh
        for t in self.cfg["kit"]["silver_tables"]:
            path = f"Tables/{schema}" if schemas else "Tables"
            body = {"path": path, "name": t,
                    "target": {"oneLake": {"workspaceId": src_ws, "itemId": src_lh, "path": f"{path}/{t}"}}}
            if self.offline or not all([src_ws, src_lh, dst_ws, dst_lh]):
                LOG.info("PLAN shortcut lh_silver_sc/%s/%s -> lh_silver/%s/%s", path, t, path, t)
                if not self.offline:
                    self.warn(f"Shortcut {t} NOT created: missing id (ingestion ws={src_ws}, lh_silver={src_lh}, "
                              f"data ws={dst_ws}, lh_silver_sc={dst_lh})")
                continue
            try:
                self.client.request("POST", f"workspaces/{dst_ws}/items/{dst_lh}/shortcuts",
                                    body, params={"shortcutConflictPolicy": "CreateOrOverwrite"}, write=True)
                LOG.info("shortcut %s/%s ok", path, t)
            except RuntimeError as exc:
                self.warn(f"Shortcut {t} not created ({exc}). Load Silver first (nb_seed_silver_fuel batch=1), "
                          "then rerun with --steps items,shortcuts,resolve")

    def step_resolve(self) -> None:
        if self.offline:
            return
        for key, ws in self.state["workspaces"].items():
            if not ws.get("id"):
                found = self.find_workspace(ws["name"])
                ws["id"] = found["id"] if found else None
            if ws.get("id") and "identity" not in ws:
                info = self.client.request("GET", f"workspaces/{ws['id']}") or {}
                ws["identity"] = info.get("workspaceIdentity")
        for name, ws_key, coll in (("lh_silver", "ingestion_engine", "lakehouses"), ("lh_silver_sc", "report_data_standard", "lakehouses"),
                                   ("wh_gold", "report_data_standard", "warehouses"), ("sqldb_control", "report_engine", "sqlDatabases"),
                                   ("sm_fuel", "report_bi_standard", "semanticModels"),
                                   ("lh_bronze", "ingestion_engine", "lakehouses"), ("sqldb_writeback", "ingestion_engine", "sqlDatabases")):
            ws_id = self.state["workspaces"].get(ws_key, {}).get("id")
            if not ws_id:
                continue
            item = next((i for i in self.client.list_all(f"workspaces/{ws_id}/{coll}") if i.get("displayName") == name), None)
            if not item:
                continue
            entry = {"workspace": ws_key, "id": item["id"], "type": coll}
            if coll == "lakehouses":
                for _ in range(30):  # wait for the SQL analytics endpoint to be provisioned
                    detail = self.client.request("GET", f"workspaces/{ws_id}/lakehouses/{item['id']}") or {}
                    sep = (detail.get("properties") or {}).get("sqlEndpointProperties") or {}
                    if sep.get("provisioningStatus") in (None, "Success"):
                        break
                    time.sleep(10)
                entry.update({"sql_endpoint_id": sep.get("id"), "sql_endpoint": sep.get("connectionString"),
                              "sql_endpoint_status": sep.get("provisioningStatus")})
            elif coll == "warehouses":
                detail = self.client.request("GET", f"workspaces/{ws_id}/warehouses/{item['id']}") or {}
                entry.update({"server": (detail.get("properties") or {}).get("connectionString"), "database": name})
            elif coll == "sqlDatabases":
                detail = self.client.request("GET", f"workspaces/{ws_id}/sqlDatabases/{item['id']}") or {}
                props = detail.get("properties") or {}
                entry.update({"server": props.get("serverFqdn"), "database": props.get("databaseName")})
            self.state["items"][name] = entry
        self.state["connections"] = {k: v for k, v in self.ecfg.get("connections", {}).items()}
        if self.wb["enabled"]:
            wb_item = self.state["items"].get("sqldb_writeback") or {}
            self.state["writeback"] = {"target_kind": self.wb["target_kind"], "identity_name": self.wb["identity_name"],
                                       "fabric_sqldb_server": wb_item.get("server"), "fabric_sqldb_database": wb_item.get("database")}
            if wb_item.get("server"):
                LOG.info("writeback target sqldb_writeback: server=%s database=%s (config server/database 'auto' resolves to these)",
                         wb_item.get("server"), wb_item.get("database"))
        self.state["generated_at"] = dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds")
        out = resolved_path(self.env)
        out.write_text(json.dumps(self.state, indent=2) + "\n", encoding="utf-8")
        LOG.info("Wrote %s", out.relative_to(KIT_ROOT))

    def count_items(self) -> None:
        print(f"\nTop-level item count per workspace ({self.env}) - Fabric limit is 1,000 items per workspace")
        print("(reports and semantic models count; tables/views/procs/table shortcuts INSIDE an item do not)\n")
        for key in self.cfg["workspaces"]:
            name = workspace_name(self.cfg, key, self.env)
            ws = self.find_workspace(name)
            if not ws:
                print(f"  {name:<45} (not found)")
                continue
            items = self.client.list_all(f"workspaces/{ws['id']}/items")
            by_type: dict[str, int] = {}
            for i in items:
                by_type[i["type"]] = by_type.get(i["type"], 0) + 1
            detail = ", ".join(f"{k}={v}" for k, v in sorted(by_type.items()))
            print(f"  {name:<45} {len(items):>5} / 1000   {detail}")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--env", required=True, choices=["DEV", "QA", "PROD"])
    ap.add_argument("--dry-run", action="store_true", help="read-only API calls; print every write it would do")
    ap.add_argument("--offline", action="store_true", help="no API calls at all; print the plan from config")
    ap.add_argument("--steps", default=",".join(ALL_STEPS), help=f"comma list of {ALL_STEPS}")
    ap.add_argument("--resolve-only", action="store_true", help="only (re)write config/resolved.<ENV>.json")
    ap.add_argument("--count-items", action="store_true", help="print top-level item counts per workspace")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()
    logging.basicConfig(level=logging.DEBUG if args.verbose else logging.INFO, format="%(levelname)-7s %(message)s")

    cfg = load_config()
    client = None
    if not args.offline:
        from common.fabric_sql import get_credential  # Azure CLI by default (KIT_CREDENTIAL=default to change)
        client = FabricClient(get_credential(), dry_run=args.dry_run)
    b = Bootstrap(cfg, args.env, client, offline=args.offline)

    if args.count_items:
        if args.offline:
            ap.error("--count-items needs API access")
        b.count_items()
        return 0

    steps = ("workspaces", "resolve") if args.resolve_only else tuple(s.strip() for s in args.steps.split(",") if s.strip())
    unknown = set(steps) - set(ALL_STEPS)
    if unknown:
        ap.error(f"unknown steps {unknown}")
    if "workspaces" not in steps:  # later steps need the workspace ids
        steps = ("workspaces",) + steps
    if args.resolve_only and client is not None:
        client.dry_run = True
    for step in ALL_STEPS:
        if step in steps:
            LOG.info("== step %s ==", step)
            getattr(b, f"step_{step}")()
    if "items" in steps and "shortcuts" in steps and not args.offline:
        LOG.info("Tip: shortcuts need the Silver tables to exist. On a new demo tenant: run nb_seed_silver_fuel batch=1, "
                 "then rerun with --steps items,shortcuts,resolve")
    LOG.info("Manual follow-ups (not automatable via public API at the time of writing):\n"
             "  1) Share wh_gold with the SQL consumers group: Read only (no ReadData/ReadAll). Keep your own account OUT of it.\n"
             "  2) Grant ReadAll on wh_gold to the sm_fuel fixed identity (REPORT-BI-STANDARD workspace identity or SP).\n"
             "  3) Grant ReadAll on lh_silver to the REPORT-ENGINE workspace identity (reads Silver through shortcuts).\n"
             "  4) Create the Fabric connections and paste their IDs (docs/DEPLOYMENT.md section 4): sqldb_control + wh_gold =\n"
             "     Organizational account (OAuth 2.0); sm_fuel = Azure Data Lake Storage Gen2 on OneLake, SSO off;\n"
             "     powerbi = '+ New' inside the refresh_sm_fuel activity (not 'Power BI semantic models').\n"
             "  After deploy_items: sm_fuel ClientScope role <- fuel-readers group; workspace monitoring (docs/DEPLOYMENT.md 10).\n"
             "  After the Silver seed: bootstrap_fabric.py --env <ENV> --steps items,shortcuts,resolve\n"
             "  5) Writeback: pl_writeback Notebook activity -> Settings -> Connection = workspace identity (after deploy_items);\n"
             "     azure_sql target: deploy/azure/deploy_writeback_hyperscale.sh; then deploy/sql/deploy_sql.sh <ENV> --target sqldb_writeback.")
    if b.state["warnings"]:
        LOG.warning("%d warning(s) - see above", len(b.state["warnings"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
