#!/usr/bin/env python3
"""Offline lint of the kit (no Fabric access needed). Exit 1 on any error.

Checks
  1. Python files compile (incl. Fabric notebook sources).
  2. YAML / JSON / .platform / .pbism / SQL project XML files parse.
  3. Fabric Warehouse T-SQL guard (src/wh-gold, tests/sql/wh_gold): forbidden types and statements
     (n-prefixed unicode types, datetime/smalldatetime, tinyint, money, text/ntext/xml/image,
     triggers, synonyms, SET TRANSACTION ISOLATION LEVEL, FOR XML, CREATE USER, materialized views,
     recursive CTEs), IDENTITY must be BIGINT without seed/increment, no DEFAULT constraints.
  4. src/fabric holds placeholders only: every GUID is a registered placeholder, a kit logicalId or zero.
  5. Cross-file consistency: control seed target_proc -> wh_gold procedures; TMDL partitions -> wh_gold
     tables; pipeline references -> logicalIds in the same workspace folder; unique logicalIds;
     writeback: pipeline / seed / notebook references -> procedures in src/writeback-db.
  6. Shell scripts pass `bash -n`.
  7. Writeback T-SQL (src/writeback-db, tests/writeback/sql): structure (parentheses, BEGIN/END, TRY/CATCH) and the
     subset shared by SQL database in Fabric, Azure SQL and SQL Server 2017+ (no Fabric-Warehouse-only syntax, no
     Azure-only features such as external tables / elastic queries).
  8. Bicep (deploy/azure): balanced braces, required parameters and API versions present (no Bicep CLI offline).
"""
from __future__ import annotations

import json
import pathlib
import py_compile
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

import yaml

KIT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(KIT / "deploy"))
from common.placeholders import PLACEHOLDERS  # noqa: E402

ERRORS: list[str] = []
INFO: list[str] = []
GUID = re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b")
SKIP_DIRS = {".git", "bin", "obj", "__pycache__"}


def files(pattern: str, root: pathlib.Path = KIT):
    for p in sorted(root.rglob(pattern)):
        if not any(part in SKIP_DIRS for part in p.parts):
            yield p


def rel(p: pathlib.Path) -> str:
    return str(p.relative_to(KIT))


# 1 ---------------------------------------------------------------- python
def check_python() -> None:
    n = 0
    for p in files("*.py"):
        try:
            py_compile.compile(str(p), doraise=True, cfile=None if p.name != "notebook-content.py" else str(p) + "c.tmp")
            n += 1
        except py_compile.PyCompileError as exc:
            ERRORS.append(f"python: {rel(p)}: {exc.msg}")
        finally:
            tmp = pathlib.Path(str(p) + "c.tmp")
            if tmp.exists():
                tmp.unlink()
    INFO.append(f"python: {n} files compiled")


# 2 ---------------------------------------------------------------- yaml/json
def check_yaml_json() -> None:
    n = 0
    for pat in ("*.yml", "*.yaml"):
        for p in files(pat):
            try:
                yaml.safe_load(p.read_text(encoding="utf-8"))
                n += 1
            except yaml.YAMLError as exc:
                ERRORS.append(f"yaml: {rel(p)}: {exc}")
    for pat in ("*.json", ".platform", "*.pbism"):
        for p in files(pat):
            try:
                json.loads(p.read_text(encoding="utf-8"))
                n += 1
            except json.JSONDecodeError as exc:
                ERRORS.append(f"json: {rel(p)}: {exc}")
    for p in files("*.sqlproj"):
        try:
            ET.parse(p)
            n += 1
        except ET.ParseError as exc:
            ERRORS.append(f"xml: {rel(p)}: {exc}")
    INFO.append(f"yaml/json/xml: {n} files parsed")


# 3 ---------------------------------------------------------------- T-SQL guard
def strip_sql(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    text = re.sub(r"--[^\n]*", " ", text)
    text = re.sub(r"'(?:''|[^'])*'", "''", text)
    return text


FORBIDDEN = [
    (r"\bn(var)?char\b", "n-prefixed unicode type (use varchar/char)"),
    (r"\bntext\b", "ntext type"),
    (r"\bdatetime\b(?!2|offset)", "datetime type (use datetime2(6))"),
    (r"\bsmalldatetime\b", "smalldatetime type"),
    (r"\bdatetime2\s*\(\s*7\s*\)", "datetime2(7) (max precision is 6)"),
    (r"\btinyint\b", "tinyint type"),
    (r"\b(small)?money\b", "money type"),
    (r"(?<!\.)\b(text|xml|image)\b(?=\s*(,|\)|NULL|NOT|$))", "text/xml/image type"),
    (r"\bcreate\s+trigger\b", "triggers"),
    (r"\bcreate\s+synonym\b", "synonyms"),
    (r"\bset\s+transaction\s+isolation\b", "SET TRANSACTION ISOLATION LEVEL"),
    (r"\bfor\s+xml\b", "FOR XML"),
    (r"\bcreate\s+user\b", "CREATE USER"),
    (r"\bmaterialized\s+view\b", "materialized views"),
    (r"\bidentity\s*\(", "IDENTITY(seed, increment) is not supported"),
    (r"\bdefault\s*\(", "DEFAULT constraints"),
    (r"\bconstraint\s+\w+\s+default\b", "DEFAULT constraints"),
]


def recursive_ctes(text: str) -> list[str]:
    found = []
    for m in re.finditer(r"(?:\bwith\b|,)\s*(\w+)\s+as\s*\(", text, flags=re.I):
        name, start, depth, i = m.group(1), m.end(), 1, m.end()
        while i < len(text) and depth:
            depth += {"(": 1, ")": -1}.get(text[i], 0)
            i += 1
        if re.search(rf"\b(from|join)\s+{re.escape(name)}\b", text[start:i], flags=re.I):
            found.append(name)
    return found


def check_tsql_fabric_dw() -> None:
    n = 0
    targets = list(files("*.sql", KIT / "src" / "wh-gold")) + list(files("*.sql", KIT / "tests" / "sql" / "wh_gold"))
    for p in targets:
        code = strip_sql(p.read_text(encoding="utf-8"))
        n += 1
        for pattern, label in FORBIDDEN:
            for m in re.finditer(pattern, code, flags=re.I | re.M):
                line = code[: m.start()].count("\n") + 1
                ERRORS.append(f"fabric-dw: {rel(p)}:{line}: {label} -> '{m.group(0)}'")
        for m in re.finditer(r"\b(\w+)\s+identity\b", code, flags=re.I):
            if m.group(1).lower() != "bigint" and m.group(1).lower() not in ("set", "insert"):
                ERRORS.append(f"fabric-dw: {rel(p)}: IDENTITY column must be BIGINT (found {m.group(1)})")
        for cte in recursive_ctes(code):
            ERRORS.append(f"fabric-dw: {rel(p)}: recursive CTE '{cte}' (not supported in Fabric Warehouse)")
        if code.count("(") != code.count(")"):
            ERRORS.append(f"tsql: {rel(p)}: unbalanced parentheses")
        begins = len(re.findall(r"\bbegin\b(?!\s+(tran|transaction|try|catch|distributed)\b)", code, flags=re.I))
        ends = len(re.findall(r"\bend\b(?!\s+(try|catch)\b)", code, flags=re.I))
        cases = len(re.findall(r"\bcase\b", code, flags=re.I))
        if begins + cases != ends:
            ERRORS.append(f"tsql: {rel(p)}: BEGIN/CASE vs END mismatch ({begins}+{cases} vs {ends})")
        if len(re.findall(r"\bbegin\s+try\b", code, flags=re.I)) != len(re.findall(r"\bend\s+try\b", code, flags=re.I)):
            ERRORS.append(f"tsql: {rel(p)}: BEGIN TRY / END TRY mismatch")
    for p in list(files("*.sql", KIT / "src" / "control-db")) + list(files("*.sql", KIT / "tests" / "sql" / "control_db")) \
            + list(files("*.sql", KIT / "monitoring")):
        code = strip_sql(p.read_text(encoding="utf-8"))
        n += 1
        if code.count("(") != code.count(")"):
            ERRORS.append(f"tsql: {rel(p)}: unbalanced parentheses")
    INFO.append(f"t-sql: {n} files scanned (Fabric DW guard on {len(targets)})")


# 4 ---------------------------------------------------------------- placeholders
def logical_ids() -> dict[str, tuple[str, pathlib.Path]]:
    ids = {}
    for p in files(".platform", KIT / "src" / "fabric"):
        doc = json.loads(p.read_text(encoding="utf-8"))
        lid = doc["config"]["logicalId"]
        if lid in ids:
            ERRORS.append(f"platform: duplicate logicalId {lid} in {rel(p)} and {rel(ids[lid][1])}")
        ids[lid] = (doc["metadata"]["displayName"], p)
    return ids


def check_placeholders() -> None:
    allowed = {v[0].lower() for v in PLACEHOLDERS.values()} | {"00000000-0000-0000-0000-000000000000"}
    allowed |= {lid.lower() for lid in logical_ids()}
    n = 0
    for p in files("*", KIT / "src" / "fabric"):
        if not p.is_file():
            continue
        for g in GUID.findall(p.read_text(encoding="utf-8", errors="ignore")):
            n += 1
            if g.lower() not in allowed:
                ERRORS.append(f"placeholder: {rel(p)}: unregistered GUID {g} (real environment id in Git?)")
    INFO.append(f"placeholders: {n} GUID occurrences checked in src/fabric")


# 5 ---------------------------------------------------------------- consistency
def check_consistency() -> None:
    wh_code = "\n".join(strip_sql(p.read_text(encoding="utf-8")) for p in files("*.sql", KIT / "src" / "wh-gold"))
    procs = {f"{s}.{n}".lower() for s, n in re.findall(r"create\s+procedure\s+\[?(\w+)\]?\.\[?(\w+)\]?", wh_code, flags=re.I)}
    tables = {f"{s}.{n}".lower() for s, n in re.findall(r"create\s+table\s+\[?(\w+)\]?\.\[?(\w+)\]?", wh_code, flags=re.I)}

    seed = (KIT / "src" / "control-db" / "seed" / "control_seed_fuel.sql").read_text(encoding="utf-8")
    seeded = re.findall(r"N'wh_gold',\s*N'([\w.]+)'", seed)
    for proc in seeded:
        if proc.lower() not in procs:
            ERRORS.append(f"consistency: seed target_proc {proc} has no CREATE PROCEDURE in src/wh-gold")
    entities = re.findall(r"\(N'((?:masterdata|fuel)\.\w+)',\s*N'(?:masterdata|fuel)'", seed)
    for ent in entities:
        if ent.lower() not in tables:
            ERRORS.append(f"consistency: seeded entity {ent} is not a wh_gold table")
    if "etl.usp_inject_failure" not in procs:
        ERRORS.append("consistency: etl.usp_inject_failure missing (used by fault injection)")

    for p in files("*.tmdl", KIT / "src" / "fabric" / "report-bi-standard"):
        text = p.read_text(encoding="utf-8")
        for entity, schema in re.findall(r"entityName:\s*(\w+)\s*\n\s*schemaName:\s*(\w+)", text):
            if f"{schema}.{entity}".lower() not in tables:
                ERRORS.append(f"consistency: {rel(p)} partition -> {schema}.{entity} not a wh_gold table")

    ids = logical_ids()
    for p in files("pipeline-content.json", KIT / "src" / "fabric"):
        text = p.read_text(encoding="utf-8")
        folder = p.parents[1]
        local = {lid for lid, (_, plat) in ids.items() if plat.parents[1] == folder}
        for ref in re.findall(r'"(?:referenceName|notebookId)":\s*"([0-9a-f-]{36})"', text):
            if ref not in local:
                ERRORS.append(f"consistency: {rel(p)} references {ref} which is not an item logicalId in {rel(folder)}")
        for proc in re.findall(r'\[ctl\]\.\[(\w+)\]', text):
            if not (KIT / "src" / "control-db" / "ctl" / "StoredProcedures" / f"{proc}.sql").exists():
                ERRORS.append(f"consistency: {rel(p)} calls ctl.{proc} which does not exist")
    INFO.append(f"consistency: {len(procs)} procs, {len(tables)} tables, {len(seeded)} seeded entities checked")


def tsql_structure(p: pathlib.Path, code: str) -> None:
    if code.count("(") != code.count(")"):
        ERRORS.append(f"tsql: {rel(p)}: unbalanced parentheses")
    begins = len(re.findall(r"\bbegin\b(?!\s+(tran|transaction|try|catch|distributed)\b)", code, flags=re.I))
    ends = len(re.findall(r"\bend\b(?!\s+(try|catch)\b)", code, flags=re.I))
    cases = len(re.findall(r"\bcase\b", code, flags=re.I))
    if begins + cases != ends:
        ERRORS.append(f"tsql: {rel(p)}: BEGIN/CASE vs END mismatch ({begins}+{cases} vs {ends})")
    for kw in ("try", "catch"):
        if len(re.findall(rf"\bbegin\s+{kw}\b", code, flags=re.I)) != len(re.findall(rf"\bend\s+{kw}\b", code, flags=re.I)):
            ERRORS.append(f"tsql: {rel(p)}: BEGIN {kw.upper()} / END {kw.upper()} mismatch")


WRITEBACK_FORBIDDEN = [
    (r"\bcreate\s+external\s+table\b", "external tables (not in the shared subset)"),
    (r"\bsp_execute_remote\b", "elastic query (Azure only)"),
    (r"\bcreate\s+(materialized\s+view|synonym)\b", "not in the shared subset"),
    (r"\bopenrowset\b", "OPENROWSET (differs per engine)"),
    (r"\bcreate\s+login\b", "logins (SQL database in Fabric has no logins)"),
]


def check_writeback() -> None:
    n = 0
    sql_files = list(files("*.sql", KIT / "src" / "writeback-db")) + list(files("*.sql", KIT / "tests" / "writeback" / "sql"))
    for p in sql_files:
        code = strip_sql(p.read_text(encoding="utf-8"))
        n += 1
        tsql_structure(p, code)
        for pattern, label in WRITEBACK_FORBIDDEN:
            if re.search(pattern, code, flags=re.I):
                ERRORS.append(f"writeback-sql: {rel(p)}: {label}")
    wb_code = "\n".join(strip_sql(p.read_text(encoding="utf-8")) for p in files("*.sql", KIT / "src" / "writeback-db"))
    procs = {f"{s}.{n}".lower() for s, n in re.findall(r"create\s+procedure\s+\[?(\w+)\]?\.\[?(\w+)\]?", wb_code, flags=re.I)}
    tables = {f"{s}.{n}".lower() for s, n in re.findall(r"create\s+table\s+\[?(\w+)\]?\.\[?(\w+)\]?", wb_code, flags=re.I)}
    for required in ("wb.fuel_transaction", "wb_stg.fuel_transaction", "wb.writeback_entity", "wb.writeback_watermark", "wb.writeback_run"):
        if required not in tables:
            ERRORS.append(f"writeback: table {required} missing in src/writeback-db")
    for required in ("wb.usp_merge_fuel_transaction", "wb.usp_log_writeback_run", "wb.usp_record_source_totals"):
        if required not in procs:
            ERRORS.append(f"writeback: procedure {required} missing in src/writeback-db")
    # references from pipelines, notebooks and the post-deployment seed
    refs = []
    for p in files("pipeline-content.json", KIT / "src" / "fabric" / "ingestion-writeback"):
        refs += [(p, f"{a}.{b}") for a, b in re.findall(r"\[(wb)\]\.\[(\w+)\]", p.read_text(encoding="utf-8"))]
    for p in files("notebook-content.py", KIT / "src" / "fabric" / "ingestion-writeback"):
        refs += [(p, r) for r in re.findall(r"\b(wb\.usp_\w+)\b", p.read_text(encoding="utf-8"))]
    seed = (KIT / "src" / "writeback-db" / "Scripts" / "PostDeployment.sql").read_text(encoding="utf-8")
    refs += [(KIT / "src" / "writeback-db" / "Scripts" / "PostDeployment.sql", r) for r in re.findall(r"'(wb\.usp_\w+)'", seed)]
    for p, ref in refs:
        if ref.lower() not in procs:
            ERRORS.append(f"writeback: {rel(p)} references {ref} which has no CREATE PROCEDURE in src/writeback-db")
    for staging in re.findall(r"'(wb_stg\.\w+)'", seed) + re.findall(r"'(wb\.\w+)'", seed):
        if staging.lower() not in tables and staging.lower() not in procs:
            ERRORS.append(f"writeback: PostDeployment.sql references {staging} which is not a table/procedure")
    # the staging table shape must equal the Copy activity mapping of the low-code path
    stg_sql = (KIT / "src" / "writeback-db" / "wb_stg" / "Tables" / "fuel_transaction.sql").read_text(encoding="utf-8")
    stg_cols = re.findall(r"^\s*\[(\w+)\]\s+\w+", stg_sql, flags=re.M)
    copy = json.loads((KIT / "src" / "fabric" / "ingestion-writeback" / "pl_writeback_copy.DataPipeline" / "pipeline-content.json").read_text(encoding="utf-8"))
    mapped = [m["sink"]["name"] for a in copy["properties"]["activities"] if a["type"] == "Copy"
              for m in a["typeProperties"]["translator"]["mappings"]]
    if mapped != stg_cols:
        ERRORS.append(f"writeback: pl_writeback_copy mapping {mapped} != wb_stg.fuel_transaction columns {stg_cols}")
    INFO.append(f"writeback: {n} T-SQL files, {len(procs)} procs, {len(tables)} tables, {len(refs)} references checked")


def check_bicep() -> None:
    n = 0
    for p in files("*.bicep", KIT / "deploy"):
        n += 1
        raw = p.read_text(encoding="utf-8")
        code = re.sub(r"//[^\n]*", "", raw)
        code = re.sub(r"'(?:\\'|[^'])*'", "''", code)
        for o, c in ("{}", "[]", "()"):
            if code.count(o) != code.count(c):
                ERRORS.append(f"bicep: {rel(p)}: unbalanced {o}{c}")
        for needle in ("azureADOnlyAuthentication: true", "autoPauseDelay:", "'HS_S_Gen5'", "AllowAllWindowsAzureIps",
                       "Microsoft.Sql/servers@2023-08-01", "Microsoft.Sql/servers/databases@2023-08-01"):
            if needle not in raw:
                ERRORS.append(f"bicep: {rel(p)}: expected '{needle}'")
    INFO.append(f"bicep: {n} file(s) checked (structure only)")


D10_FILES = ["README.md", "d10_prepare.py", "d10_preflight.py", "d10_reset.py", "d10_live_queries.sql",
             "d10_bronze_checks.sql", "expected_output.md"]
D10_SQL_WORDS = set("""select from where order by top count_big count distinct sum case when then else end as and or is null
    between group desc asc in not cast int bigint decimal on join left inner""".split())


def check_d10_pack() -> None:
    """demos/D10: files present, STEP labels in RUNBOOK order, live T-SQL resolves against the wb schema, Spark cells,
    driver notebook targets / run ids, every kit path cited by the pack exists."""
    d10 = KIT / "demos" / "D10"
    for name in D10_FILES:
        if not (d10 / name).exists():
            ERRORS.append(f"d10: demos/D10/{name} missing")
    driver_dir = KIT / "src" / "fabric" / "ingestion-writeback" / "nb_d10_demo_driver.Notebook"
    for name in (".platform", "notebook-content.py"):
        if not (driver_dir / name).exists():
            ERRORS.append(f"d10: {rel(driver_dir / name)} missing")
    if ERRORS and any(e.startswith("d10:") for e in ERRORS):
        return
    # --- live T-SQL: '-- STEP n' labels 1..8 in order; RUNBOOK D10 has steps 1..8
    live_raw = (d10 / "d10_live_queries.sql").read_text(encoding="utf-8")
    steps = [int(s) for s in re.findall(r"^-- STEP (\d+)\b", live_raw, flags=re.M)]
    if steps != list(range(1, 9)):
        ERRORS.append(f"d10: d10_live_queries.sql STEP labels {steps} != 1..8 in order")
    runbook = (KIT / "docs" / "RUNBOOK.md").read_text(encoding="utf-8")
    m = re.search(r"^### D10 .*?(?=^### )", runbook, flags=re.M | re.S)
    rb_steps = [int(s) for s in re.findall(r"^  (\d+)\. \(", m.group(0), flags=re.M)] if m else []
    if rb_steps[:8] != list(range(1, 9)):
        ERRORS.append(f"d10: RUNBOOK D10 steps {rb_steps} do not start with 1..8")
    for name in D10_FILES[1:] + ["nb_d10_demo_driver"]:
        if m and name not in m.group(0):
            ERRORS.append(f"d10: RUNBOOK D10 section does not mention {name}")
    live = strip_sql(live_raw)
    tsql_structure(d10 / "d10_live_queries.sql", live)
    wb_files = list(files("*.sql", KIT / "src" / "writeback-db"))
    wb_code = "\n".join(strip_sql(f.read_text(encoding="utf-8")) for f in wb_files)
    objects = {f"{s}.{n}".lower() for s, n in re.findall(r"create\s+(?:table|view|procedure)\s+\[?(\w+)\]?\.\[?(\w+)\]?", wb_code, flags=re.I)}
    known = {c.lower() for c in re.findall(r"^\s*\[(\w+)\]\s+\w+", "\n".join(f.read_text(encoding="utf-8") for f in wb_files), flags=re.M)}
    known |= {a.lower() for a in re.findall(r"\bAS\s+(\w+)", wb_code, flags=re.I)}
    known |= {c.lower() for c in re.findall(r"\b[a-z]{1,2}\.(\w+)", wb_code)}
    for ref in re.findall(r"\b(wb(?:_stg)?\.\w+)", live):
        if ref.lower() not in objects:
            ERRORS.append(f"d10: d10_live_queries.sql references {ref}, not created in src/writeback-db")
    aliases = {a.lower() for a in re.findall(r"\bAS\s+(\w+)", live, flags=re.I)}
    body = re.sub(r"\bwb(?:_stg)?\.\w+", " ", live)
    unknown = sorted({tok for tok in re.findall(r"\b[a-z_][a-z0-9_]*\b", body.lower())
                      if tok not in known | aliases | D10_SQL_WORDS})
    if unknown:
        ERRORS.append(f"d10: d10_live_queries.sql uses identifiers not found in the wb schema: {unknown}")
    # --- Spark SQL cells
    spark_raw = (d10 / "d10_bronze_checks.sql").read_text(encoding="utf-8")
    cells = re.findall(r"^-- CELL (\w+)", spark_raw, flags=re.M)
    if cells != ["1a", "1b", "1c", "4a", "4b", "4c", "4d"]:
        ERRORS.append(f"d10: d10_bronze_checks.sql cells {cells} != 1a-1c, 4a-4d")
    spark = strip_sql(spark_raw)
    if spark.count("(") != spark.count(")"):
        ERRORS.append("d10: d10_bronze_checks.sql unbalanced parentheses")
    for needle in ("DESCRIBE HISTORY lh_bronze.dbo.fuel_transaction", "SHOW TBLPROPERTIES lh_bronze.dbo.fuel_transaction",
                   "table_changes('lh_bronze.dbo.fuel_transaction', 2, 4)"):
        if needle not in spark_raw:
            ERRORS.append(f"d10: d10_bronze_checks.sql lacks {needle}")
    # --- driver notebook: child notebooks exist (displayName), run ids
    names = set()
    for plat in files(".platform", KIT / "src" / "fabric"):
        names.add(json.loads(plat.read_text(encoding="utf-8"))["metadata"]["displayName"])
    drv = (driver_dir / "notebook-content.py").read_text(encoding="utf-8")
    if "notebookutils.notebook.run(" not in drv:
        ERRORS.append("d10: nb_d10_demo_driver does not call notebookutils.notebook.run")
    for var in ("writeback_notebook", "seed_notebook"):
        mm = re.search(rf'^{var}\s*=\s*"([^"]+)"', drv, flags=re.M)
        if not mm or mm.group(1) not in names:
            ERRORS.append(f"d10: nb_d10_demo_driver {var} = {mm.group(1) if mm else '?'} is not a notebook in src/fabric")
    if not re.search(r'^run_prefix\s*=\s*"D10"', drv, flags=re.M) or \
            not all(f'f"{{p}}-{s}"' in drv for s in ("R1", "FAIL", "R2", "R3")):
        ERRORS.append("d10: nb_d10_demo_driver run ids must be D10-R1, D10-FAIL, D10-R2, D10-R3")
    # --- every kit path the pack cites exists
    cited = 0
    texts = [d10 / n for n in D10_FILES] + [driver_dir / "notebook-content.py", KIT / "docs" / "RUNBOOK.md"]
    for f in texts:
        for path in set(re.findall(r"\b((?:deploy|src|demos|tests|docs|config)/[\w./-]+\.(?:py|sh|ps1|sql|md|bicep|yml|json))\b",
                                   f.read_text(encoding="utf-8"))):
            if "resolved." in path or "<" in path:
                continue
            cited += 1
            if not (KIT / path).exists():
                ERRORS.append(f"d10: {rel(f)} cites {path}, which does not exist")
    INFO.append(f"d10 pack: {len(D10_FILES)} files, STEP 1-8, {len(cells)} Spark cells, driver targets ok, {cited} cited paths checked")


# 6 ---------------------------------------------------------------- shell
def check_shell() -> None:
    for p in files("*.sh"):
        r = subprocess.run(["bash", "-n", str(p)], capture_output=True, text=True)
        if r.returncode:
            ERRORS.append(f"bash: {rel(p)}: {r.stderr.strip()}")
    INFO.append("shell: bash -n done")


def main() -> int:
    for check in (check_python, check_yaml_json, check_tsql_fabric_dw, check_placeholders, check_consistency, check_shell,
                  check_writeback, check_bicep, check_d10_pack):
        check()
    for line in INFO:
        print("OK  ", line)
    for line in ERRORS:
        print("ERR ", line)
    print(f"\n{len(ERRORS)} error(s)")
    return 1 if ERRORS else 0


if __name__ == "__main__":
    sys.exit(main())
