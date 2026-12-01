#!/usr/bin/env python3
"""Guards the "no real environment IDs in Git" rule for src/fabric.

Scans every file under src/fabric for values found in config/resolved.<ENV>.json (workspace ids,
item ids, SQL endpoints) or in config/environments.yml connections, and reports them. With --fix
it swaps each real value back to its logical placeholder (deploy/common/placeholders.py) - useful
after editing a pipeline or model in a Git-synced DEV workspace.

  python deploy/cicd/check_placeholders.py          # CI gate (exit 1 if real IDs are found)
  python deploy/cicd/check_placeholders.py --fix    # rewrite files in place
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
from common.kitconfig import ENVS, KIT_ROOT, is_placeholder, load_config, resolved_path  # noqa: E402
from common.placeholders import PLACEHOLDERS, lookup  # noqa: E402


GUID_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


def reverse_map() -> dict[str, str]:
    cfg = load_config()
    mapping: dict[str, str] = {}
    for env in ENVS:
        env_block = cfg["environments"].get(env, {})
        sources = {"connections": env_block.get("connections", {}), "writeback": env_block.get("writeback") or {}}
        path = resolved_path(env)
        if path.exists():
            sources.update(json.loads(path.read_text(encoding="utf-8")))
        for _, (placeholder, _desc, dotted) in PLACEHOLDERS.items():
            if not dotted:
                continue
            real = lookup(sources, dotted)
            # only ids and host names are environment-specific enough to search for ("auto", item names are not)
            if not isinstance(real, str) or is_placeholder(real) or real == placeholder:
                continue
            if not (GUID_RE.match(real) or "." in real):
                continue
            mapping[real] = placeholder
            mapping[real.lower()] = placeholder
    return mapping


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--fix", action="store_true")
    args = ap.parse_args()
    mapping = reverse_map()
    if not mapping:
        print("No resolved IDs known yet (no config/resolved.*.json) - nothing to check.")
        return 0
    findings = 0
    for f in sorted((KIT_ROOT / "src" / "fabric").rglob("*")):
        if not f.is_file() or f.name == "parameter.yml":
            continue
        text = f.read_text(encoding="utf-8", errors="ignore")
        new = text
        for real, placeholder in mapping.items():
            if real in new:
                findings += 1
                print(f"{f.relative_to(KIT_ROOT)}: real id {real} -> {placeholder}")
                new = new.replace(real, placeholder)
        if args.fix and new != text:
            f.write_text(new, encoding="utf-8")
    if findings and not args.fix:
        print(f"{findings} real environment id(s) found in src/fabric. Run with --fix.")
        return 1
    print("OK - src/fabric contains placeholders only." if not findings else f"Fixed {findings} occurrence(s).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
