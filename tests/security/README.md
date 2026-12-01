# Security tests - "security once, as data" (illustrative)

One entitlement table, **`wh_gold.sec.user_client`**, drives both enforcement points:

| Surface | Mechanism | Identity evaluated |
|---|---|---|
| SQL tools (Qlik, Tableau, CQT, ad-hoc) on `rpt_fuel.*` | Warehouse RLS: `sec.fn_client_filter` + `sec.client_scope_policy` (4 tables) | `USER_NAME()` of the signed-in Entra user |
| Power BI on `sm_fuel` (Direct Lake on OneLake, fixed identity) | Model role `ClientScope` filtering via `sec_user_client` | `USERPRINCIPALNAME()` of the report viewer |

Business users never get OneLake/ReadAll on `wh_gold`; the model reads with its fixed identity (SSO off).

## Setup (once per environment)

1. Two Entra **test users** A and B (not in the engineers group, no workspace role on the DATA/ENGINE workspaces).
2. Add both to `grp-fabric-<env>-sql-consumers` and `grp-fabric-<env>-fuel-readers`.
3. Share `wh_gold` with the SQL consumers group: **Read** only (no "Read all data", no ReadAll).
4. `grp-fabric-<env>-fuel-readers` is **Viewer** on REPORT-BI-STANDARD (bootstrap) and is a member of role
   `ClientScope` on `sm_fuel` (semantic model > Security > ClientScope > add the group).
5. Load the demo entitlements:
   `python deploy/sql/run_sql.py --env DEV --target wh_gold --file src/wh-gold/seed/seed_security_demo.sql --var TestUserA=<upnA> --var TestUserB=<upnB>`
   (or `deploy/sql/deploy_sql.sh DEV --target wh_gold --seed-security`).

## Test 1 - SQL (warehouse RLS)

Run `rls_check.sql` as user A, then as user B.

## Test 2 - Power BI (model RLS)

* Semantic model `sm_fuel` > **Security** > `ClientScope` > **Test as role** > *Now viewing as*: `ClientScope` +
  **Other user** = user A's UPN. Open the report; repeat for user B.
* Or sign in as user A / B in a private browser window and open the report (Viewer role).
* Run `tests/dax/parity.dax` in "view as" mode and compare with the SQL result of `rls_check.sql` step 3.

## Expected results (demo data, synthetic)

| Check | Admin / engineer (rls_bypass) | Test user A | Test user B |
|---|---|---|---|
| `SELECT USER_NAME()` | own UPN | `<upn A>` | `<upn B>` |
| Clients visible in `rpt_fuel.v_fuel_transactions` | CL-0001 .. CL-0025 (+ NULL for late-arriving rows) | CL-0001, CL-0002, CL-0003 | CL-0004, CL-0005, CL-0006 |
| `SUM(fuel_spend)` from `v_fuel_spend_daily` | grand total | total of CL-0001..0003 | total of CL-0004..0006 |
| Power BI `[Fuel Spend]` card | grand total (workspace member: no RLS) | = SQL value for A | = SQL value for B |
| Power BI client slicer | all clients | 3 clients | 3 clients |
| `SELECT * FROM sec.user_client` | rows | permission error | permission error |
| `card_number_masked` as member of `rpt_fuel_limited` | n/a | permission error | permission error |
| `driver_name` in `masterdata.dim_driver` (if granted) | unmasked (UNMASK) | `AXXXX` style masked | masked |

A user with **no** row in `sec.user_client` sees **zero rows** in both tools (deny by default).

## Gotchas validated by these tests

* **Case**: the warehouse collation is case-sensitive; UPNs are stored lower-case and compared to `LOWER(USER_NAME())`.
* **Workspace roles bypass model RLS**: Admin/Member/Contributor on REPORT-BI-STANDARD always see everything.
  Test with Viewers.
* **Warehouse RLS applies to dbo/admins too**: that is why the ETL identity, the deployment SP and data stewards
  are in the database role `rls_bypass` (otherwise MERGE/UPDATE in the load procs would only see their own rows).
* If `USER_NAME()` does not return the UPN in your tenant (e.g. guest users), switch the predicate to the value
  that query 1 returns (for example `SUSER_SNAME()`), and keep `sec.user_client.user_upn` in that format.
