# Alternatives (not deployed)

Files here are **not** inside any `*.SemanticModel` folder on purpose: fabric-cicd uploads every
file in an item folder as a definition part, so alternates must live outside.

## `sm_fuel.directlake-on-sql.expressions.tmdl`

Direct Lake **on SQL** variant of `sm_fuel` (uses the warehouse SQL endpoint via `Sql.Database`).

Use it only if the OneLake flavor cannot be used in your tenant. Consequences:

* `wh_gold` has SQL row-level security (`sec.client_scope_policy`). Direct Lake on SQL **detects SQL-based
  security and falls back to DirectQuery** for every query (slower), and evaluates the warehouse RLS as the
  connection identity - with a fixed identity that identity sees everything, so the model role `ClientScope`
  is still required.
* Views would also be allowed (they fall back to DirectQuery), but this kit keeps the model on tables.

To switch:
1. Replace `definition/expressions.tmdl` with this file's content.
2. In every `definition/tables/*.tmdl` change `expressionSource: 'DirectLake - wh_gold'` to
   `expressionSource: DatabaseQuery`.
3. Parameterize the SQL endpoint host and the warehouse item id (see `docs/PLACEHOLDERS.md`,
   `P_WH_ENDPOINT` and `P_WH_GOLD_ID`).

**Recommended for Wheels: keep Direct Lake on OneLake** (no fallback, faster, model RLS + fixed identity).
