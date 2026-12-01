# D10 demo pack: Writeback Bronze → SQL (check 9), quick start

D10 runs at 15:35 for 20 min. It proves CHECK 9: a Bronze change lands in the SQL database exactly once. The default target is the Fabric SQL database `sqldb_writeback`. Azure SQL Database Hyperscale is an option. Full talk track: `docs/RUNBOOK.md` D10. Design: `docs/WRITEBACK.md`. All data is synthetic.

| File | Use |
|---|---|
| `d10_prepare.py` | One command to bring DEV or QA to "ready for D10" (idempotent). Use `--dry-run` to print the plan and `--skip-<step>` / `--from <step>` to control it. |
| `d10_preflight.py` | Green/red readiness checks. Exit code 1 on any RED. |
| `d10_reset.py` | Back to the pre-demo state (rehearsals, after the session). |
| `d10_live_queries.sql` | Every live T-SQL query, labelled `-- STEP 2` … `-- STEP 8`. Paste into the SQL editor of `sqldb_writeback`. |
| `d10_bronze_checks.sql` | Spark SQL cells for steps 1 and 4 (history, CDF property, `table_changes` of versions 2–4, counts). |
| `expected_output.md` | Exact expected output per step, for narrating. |
| `src/fabric/ingestion-writeback/nb_d10_demo_driver.Notebook` | One-click fallback: R1 → mutate → FAIL → R2 → R3 + summary (deployed by fabric-cicd). |

## Prerequisites

- **Config:** `config/environments.yml` is filled for the environment, and `environments.<ENV>.writeback.enabled: true`.
  - For Azure SQL: `target_kind: azure_sql`, the `azure_sql` block, and `server`/`database` after the first Hyperscale deploy.
  - The two optional connections may stay `<PLACEHOLDER>`.
- **Workstation:** Python 3.11 + `pip install -r deploy/requirements.txt`, ODBC Driver 18, bash (or PowerShell 7 with `--shell pwsh`), .NET 8 SDK + SqlPackage (or `--no-build` with a prebuilt dacpac), Azure CLI (`az login`; + Bicep for Hyperscale).
- **Rights:**
  - Fabric admin on the workspaces;
  - tenant setting "Service principals can call Fabric public APIs" (if you run as a service principal);
  - for `CREATE USER … FROM EXTERNAL PROVIDER` in the Fabric SQL database, Directory Readers. Otherwise set `WB_CREATE_USER_MODE=sid`.
- **Capacity:** running (not paused) for DEV and QA.

## T-minus: the night before (Tuesday Dec 1)

1. Preview the plan: `python demos/D10/d10_prepare.py --env QA --dry-run`.
2. Prepare QA: `python demos/D10/d10_prepare.py --env QA --yes`. Expected ending: `READY for D10`.
3. Rehearse in QA. This leaves QA in the **end state**, which is the fallback:
   - either `python tests/writeback/run_writeback_check.py --env QA --reset --run-prefix D10`, which ends with `CHECK 9 PASSED (PASS=…)`;
   - or run `nb_d10_demo_driver` in QA (`reset_first = True`).
   Then check `python tests/writeback/run_writeback_check.py --env QA --assert-only --run-prefix D10`, which should show W00–W06 PASS. Compare the sums and checksums with `expected_output.md` and correct the file if they differ.
4. Prepare DEV: `python demos/D10/d10_prepare.py --env DEV --yes`. Expected ending: `READY for D10`.
   - If you rehearse in DEV too, finish with `python demos/D10/d10_reset.py --env DEV --yes`.
   - Do **not** run the writeback in DEV after the reset ("run 0 not yet executed").
5. Hyperscale option: add `--target azure_sql` to steps 1–4. On the first run the script stops after the `hyperscale` step and prints the `server`/`database` lines to put in `config/environments.yml`. Paste them in, then resume with `--from params --yes`.

## 15:30 (before BUILD 4 ends)

1. `python demos/D10/d10_preflight.py --env DEV`: all GREEN, exit code 0. If anything is RED, the line says what to run (usually `d10_reset.py --env DEV --yes`, about 5–10 min).
2. Warm the Spark sessions: open `nb_writeback_bronze_to_sql` and `nb_seed_bronze_fuel` in DEV-Shared-INGESTION-ENGINE and run their first cell.
3. Open these tabs:
   - the SQL editor of `sqldb_writeback` with `d10_live_queries.sql` pasted;
   - a notebook attached to `lh_bronze` with the cells of `d10_bronze_checks.sql`;
   - a terminal in the kit root;
   - `expected_output.md`.
4. Hyperscale only: run one query against the database (resume check) and allow your client IP if needed.

## Live order (matches RUNBOOK D10 steps 1–8)

| Step | Where | Action | Expect |
|---|---|---|---|
| 1 | Spark | `d10_bronze_checks.sql` cells 1a–1c | version 1 = 50,000 rows, CDF true |
| 2 | SQL | `-- STEP 2` | entity row, watermark **-1**, 0 rows |
| 3 | Notebook | `nb_writeback_bronze_to_sql` `run_id = D10-R1`, then `-- STEP 3` | 50,000 inserted, watermark 1, parity_ok 1 |
| 4 | Notebook + Spark | `nb_seed_bronze_fuel` `batch = mutate`; cells 4a–4d; `-- STEP 4` | insert 30, update 120+120, delete 15; target unchanged |
| 5 | Notebook | `run_id = D10-FAIL`, `inject_failure = True` (fails on purpose); `-- STEP 5` | Failed, watermark **still 1**, 0 rows with D10-FAIL |
| 6 | Notebook | `run_id = D10-R2`, `inject_failure = False`; `-- STEP 6` | 30 / 120 / 15, BT-0000407 +1.00, soft deletes |
| 7 | Notebook | `run_id = D10-R3`; `-- STEP 7` | NoChange, watermark 4 |
| 8 | Terminal + SQL | `python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10`; `-- STEP 8` | W00–W06 PASS, 50,015 active, parity_ok 1 |

## Reset (rehearsals, after the session)

`python demos/D10/d10_reset.py --env DEV --yes`. It runs seed `batch=reset`, then `batch=1`, then `reset_writeback_demo.sql`, then the preflight. Add `--dry-run` to preview.

Schema, grants, items and the schedule are untouched. To redeploy those, use `d10_prepare.py`.

## Fallbacks (in this order)

1. **A step is slow or a parameter goes wrong:** run `nb_d10_demo_driver` in DEV (`reset_first = True` if DEV is no longer in the start state). It runs the whole sequence with the same run ids and prints a PASS table, so step 8 and the queries still work.
2. **DEV is broken:** switch to **QA**, which holds the rehearsed end state. Run the `-- STEP 8` queries in QA's `sqldb_writeback` and `python tests/writeback/run_writeback_check.py --env QA --assert-only --run-prefix D10`.
3. **No tenant:** narrate from `expected_output.md`.

**Not validated on a tenant:** this pack was checked offline only (lint, dry-runs, mocks). Rehearse in QA the night before. See `docs/WRITEBACK.md` §10.
