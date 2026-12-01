# CHECK 9 — “A Bronze change lands in the SQL database exactly once”

Writeback Bronze → SQL (SQL database in Fabric by default, or Azure SQL Database Hyperscale). Synthetic data only.

| Step | Action | Expected |
|---|---|---|
| start | Bronze holds batch 1 (50,000 rows, CDF on); target empty, watermark `-1` | T-minus state |
| **(a)** run 1 | `nb_writeback_bronze_to_sql` (`run_id = <prefix>-R1`) | **50,000 inserted**, 0 updated, 0 soft-deleted; watermark = Bronze version 1 |
| mutate | `nb_seed_bronze_fuel` `batch = mutate` | Bronze CDF: 30 `insert`, 120 `update_preimage` + 120 `update_postimage`, 15 `delete`; Bronze = 50,015 rows |
| **(d)** failure | `inject_failure = True` (`<prefix>-FAIL`) | job **Failed**; run log `Failed`; 0 rows stamped with the failed run id; watermark **unchanged** |
| **(b)** run 2 | `<prefix>-R2` (catches up the failed attempt) | **30 inserted, 120 updated, 15 soft-deleted** (165 rows stamped); watermark = Bronze version 4 |
| **(c)** run 3 | `<prefix>-R3`, no new Bronze version | **0 changes**, status `NoChange`, watermark unchanged |
| **(e)** parity | `w05`, `w06` | active rows **50,015** = Bronze; `SUM(amount)` = Bronze; row-hash checksum = Bronze; 50,030 keys once each (15 soft-deleted) |

Bronze versions assume a fresh table (`batch = reset`: version 0 = create; batch 1 = version 1; mutate = versions 2, 3, 4).

## Run it

```bash
# full sequence from the T-minus state (Bronze batch 1 loaded, target empty)
python tests/writeback/run_writeback_check.py --env DEV
# demo tenant rehearsal: reset Bronze + target, load batch 1, then the full sequence
python tests/writeback/run_writeback_check.py --env DEV --reset
# after the live D10 demo (notebook run by hand with run_id D10-R1, D10-FAIL, D10-R2, D10-R3)
python tests/writeback/run_writeback_check.py --env DEV --assert-only --run-prefix D10
# any time (CI smoke): objects present + parity with the last Bronze control totals
python tests/run_smoke_tests.py --env DEV --writeback
```

## SQL assertions (`sql/`)

| File | Checks | Needs `$(RunPrefix)` |
|---|---|---|
| `w00_schema_ready.sql` | objects, entity row, watermark row exist | no |
| `w01_run1_initial_load.sql` | (a) run 1 = 50,000 / 0 / 0 | yes |
| `w02_failed_run_rolled_back.sql` | (d) failed run logged, no rows with its run id, watermark not moved, run 2 started from it | yes |
| `w03_run2_mutations.sql` | (b) run 2 = 30 / 120 / 15, 165 rows stamped, 15 soft-deleted with timestamp | yes |
| `w04_run3_no_change.sql` | (c) run 3 = 0 changes, watermark = run 2 | yes |
| `w05_parity_with_bronze.sql` | (e) active rows, `SUM(amount)`, row-hash checksum = Bronze snapshot of the last run | no (SKIP before run 1) |
| `w06_exactly_once.sql` | final state: no duplicate key, 50,015 active + 15 soft-deleted | no (final state only) |

How parity works: after every run the notebook computes, **in Spark**, control totals of the Bronze snapshot it synchronised to
(`VERSION AS OF`): `COUNT(*)`, `SUM(amount)` and the sum of the first 4 bytes of `SHA2_256(canonical row)`. It stores them with
`wb.usp_record_source_totals`; `w05` recomputes the same totals from the target (the stored `row_hash` was computed in SQL by the
MERGE procedure from the same canonical string). Equal totals = every active row arrived once with identical values.

Not validated on a tenant: the canonical string must produce byte-identical input in Spark and in SQL (decimals keep their scale,
timestamps as UTC epoch microseconds, `NULL` → empty). If `w05` reports a checksum mismatch with equal rows and amounts,
check the session time zone (UTC) first.
