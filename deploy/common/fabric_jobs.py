"""Small Fabric REST helpers shared by the writeback tests and the D10 demo pack (illustrative).

* Fabric REST v1 (scope https://api.fabric.microsoft.com/.default): list items, run a notebook on demand through the
  Job Scheduler (legacy query form `/items/{id}/jobs/instances?jobType=RunNotebook`, still supported) and poll the job
  instance until Completed / Failed / Cancelled / Deduped, list item schedules.
* OneLake (ADLS Gen2-compatible DFS API, scope https://storage.azure.com/.default): list a folder and read a small file,
  used to inspect a Delta table's _delta_log without Spark.
"""
from __future__ import annotations

import json
import time
from typing import Any

import requests

from common.kitconfig import resolved_path, workspace_name

API = "https://api.fabric.microsoft.com/v1"
FABRIC_SCOPE = "https://api.fabric.microsoft.com/.default"
STORAGE_SCOPE = "https://storage.azure.com/.default"
ONELAKE_DFS = "https://onelake.dfs.fabric.microsoft.com"
TERMINAL = {"Completed", "Failed", "Cancelled", "Deduped"}


class FabricApi:
    def __init__(self, credential):
        self.credential = credential

    def _headers(self, scope: str = FABRIC_SCOPE) -> dict:
        return {"Authorization": f"Bearer {self.credential.get_token(scope).token}", "Content-Type": "application/json"}

    def get(self, url: str) -> dict:
        for _ in range(8):
            r = requests.get(url if url.startswith("http") else f"{API}/{url}", headers=self._headers(), timeout=60)
            if r.status_code == 429:
                time.sleep(int(r.headers.get("Retry-After", "20")))
                continue
            r.raise_for_status()
            return r.json() if r.content else {}
        raise RuntimeError(f"GET {url}: still throttled")

    def list_all(self, path: str) -> list[dict]:
        out, url = [], f"{API}/{path}"
        while url:
            body = self.get(url)
            out.extend(body.get("value", []))
            url = body.get("continuationUri")
        return out

    # ---------------------------------------------------------------- workspaces / items
    def workspace_id(self, cfg: dict, env: str, key: str = "ingestion_engine") -> str:
        path = resolved_path(env)
        if path.exists():
            ws = (json.loads(path.read_text(encoding="utf-8")).get("workspaces", {}).get(key) or {}).get("id")
            if ws:
                return ws
        name = workspace_name(cfg, key, env)
        found = next((w for w in self.list_all("workspaces") if w.get("displayName") == name), None)
        if not found:
            raise RuntimeError(f"workspace {name} not found - run deploy/bootstrap/bootstrap_fabric.py --env {env}")
        return found["id"]

    def items(self, ws_id: str, item_type: str | None = None) -> list[dict]:
        return self.list_all(f"workspaces/{ws_id}/items" + (f"?type={item_type}" if item_type else ""))

    def item_id(self, ws_id: str, item_type: str, name: str, required: bool = True) -> str | None:
        found = next((i for i in self.items(ws_id, item_type) if i.get("displayName") == name), None)
        if not found and required:
            raise RuntimeError(f"{item_type} {name} not found in workspace {ws_id} - deploy it first")
        return found["id"] if found else None

    def schedules(self, ws_id: str, item_id: str, job_type: str) -> list[dict]:
        return self.list_all(f"workspaces/{ws_id}/items/{item_id}/jobs/{job_type}/schedules")

    # ---------------------------------------------------------------- notebook jobs
    def run_notebook(self, ws_id: str, nb_id: str, params: dict[str, Any], timeout_s: int = 1800,
                     on_poll=None) -> dict:
        """Runs a notebook on demand and waits; returns the job instance (status, failureReason, exitValue if any)."""
        def typed(v):
            if isinstance(v, bool):
                return {"value": v, "type": "bool"}
            if isinstance(v, int):
                return {"value": v, "type": "int"}
            return {"value": str(v), "type": "string"}

        body = {"executionData": {"parameters": {k: typed(v) for k, v in params.items()}}}
        url = f"{API}/workspaces/{ws_id}/items/{nb_id}/jobs/instances?jobType=RunNotebook"
        for _ in range(10):
            r = requests.post(url, headers=self._headers(), json=body, timeout=60)
            if r.status_code != 429:
                break
            time.sleep(int(r.headers.get("Retry-After", "30")))
        if r.status_code != 202:
            raise RuntimeError(f"run notebook -> HTTP {r.status_code}: {r.text[:1000]}")
        location = r.headers["Location"]
        wait = int(r.headers.get("Retry-After", "20"))
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            time.sleep(max(wait, 10))
            job = self.get(location)
            if on_poll:
                on_poll(job)
            if job.get("status") in TERMINAL:
                return job
        raise TimeoutError(f"notebook job did not finish in {timeout_s}s ({location})")

    # ---------------------------------------------------------------- OneLake (DFS)
    def onelake_list(self, ws_id: str, directory: str) -> list[dict]:
        r = requests.get(f"{ONELAKE_DFS}/{ws_id}", params={"resource": "filesystem", "recursive": "false", "directory": directory},
                         headers={**self._headers(STORAGE_SCOPE), "x-ms-version": "2023-11-03"}, timeout=60)
        if r.status_code == 404:
            return []
        r.raise_for_status()
        return r.json().get("paths", [])

    def onelake_read(self, ws_id: str, path: str) -> str:
        r = requests.get(f"{ONELAKE_DFS}/{ws_id}/{path}", headers={**self._headers(STORAGE_SCOPE), "x-ms-version": "2023-11-03"},
                         timeout=60)
        r.raise_for_status()
        return r.text
