"""Minimal SQL helper for Fabric Warehouse / Fabric SQL database with an Entra access token.

* Auth: azure-identity credential -> token for https://database.windows.net/.default,
  passed to ODBC Driver 18 via SQL_COPT_SS_ACCESS_TOKEN (1256).
* Scripts: supports GO batch separators, SQLCMD $(Var) substitution and ':r <relative path>' includes.
"""
from __future__ import annotations

import pathlib
import re
import struct
from typing import Any, Iterable

SQL_SCOPE = "https://database.windows.net/.default"
SQL_COPT_SS_ACCESS_TOKEN = 1256
_GO = re.compile(r"^\s*GO\s*(--.*)?$", re.IGNORECASE)
_INCLUDE = re.compile(r"^\s*:r\s+(.+?)\s*$", re.IGNORECASE)
_VAR = re.compile(r"\$\((\w+)\)")


def get_credential():
    from azure.identity import DefaultAzureCredential
    return DefaultAzureCredential(exclude_interactive_browser_credential=False)


def connect(server: str, database: str, credential=None, timeout: int = 60):
    import pyodbc  # imported lazily so linting works without the ODBC driver

    credential = credential or get_credential()
    token = credential.get_token(SQL_SCOPE).token.encode("utf-16-le")
    token_struct = struct.pack(f"<I{len(token)}s", len(token), token)
    host = server if "," in server else f"{server},1433"
    conn_str = (
        "Driver={ODBC Driver 18 for SQL Server};"
        f"Server=tcp:{host};Database={database};"
        "Encrypt=yes;TrustServerCertificate=no;"
        f"Connection Timeout={timeout};"
    )
    conn = pyodbc.connect(conn_str, attrs_before={SQL_COPT_SS_ACCESS_TOKEN: token_struct}, autocommit=True)
    return conn


def expand_includes(path: pathlib.Path, _depth: int = 0) -> str:
    if _depth > 10:
        raise RecursionError("Too many nested :r includes")
    out: list[str] = []
    for line in path.read_text(encoding="utf-8").splitlines():
        m = _INCLUDE.match(line)
        if m:
            inc = (path.parent / m.group(1).strip().strip('"')).resolve()
            out.append(expand_includes(inc, _depth + 1))
            out.append("GO")
        else:
            out.append(line)
    return "\n".join(out)


def substitute(text: str, variables: dict[str, str] | None) -> str:
    variables = variables or {}

    def repl(m: re.Match) -> str:
        name = m.group(1)
        if name not in variables:
            raise KeyError(f"SQLCMD variable $({name}) has no value")
        return str(variables[name])

    return _VAR.sub(repl, text)


def split_batches(text: str) -> list[str]:
    batches, current = [], []
    for line in text.splitlines():
        if _GO.match(line):
            if "".join(current).strip():
                batches.append("\n".join(current))
            current = []
        else:
            current.append(line)
    if "".join(current).strip():
        batches.append("\n".join(current))
    return batches


def run_batches(conn, batches: Iterable[str]) -> list[list[dict[str, Any]]]:
    """Executes batches; returns every result set as a list of dict rows."""
    results: list[list[dict[str, Any]]] = []
    cur = conn.cursor()
    for batch in batches:
        cur.execute(batch)
        while True:
            if cur.description:
                cols = [c[0] for c in cur.description]
                results.append([dict(zip(cols, row)) for row in cur.fetchall()])
            if not cur.nextset():
                break
    return results


def run_script(conn, path: pathlib.Path, variables: dict[str, str] | None = None) -> list[list[dict[str, Any]]]:
    text = substitute(expand_includes(path), variables)
    return run_batches(conn, split_batches(text))
