# Placeholders and values you must fill

Nothing in this kit contains real Wheels identifiers. Two kinds of placeholders exist.

## A. Configuration values (fill before running anything)

All in `config/environments.yml` (no secrets there):

| Key | Meaning | Where to get it |
|---|---|---|
| `kit.tenant_id` | Entra tenant id | Entra admin center |
| `kit.demo_prefix` | optional workspace prefix for a demo tenant (default empty) | your choice |
| `kit.audit_columns.*` | names of the partner framework’s CDC columns | Trility (Scott Lake / Colin Gardner) |
| `environments.<ENV>.capacity_id` / `regulated_capacity_id` | Fabric capacity ids | Fabric admin portal / `GET /v1/capacities` |
| `environments.<ENV>.groups.*.object_id` (+ names) | `grp-fabric-<env>-engineers`, `-fuel-readers`, `-sql-consumers` | Entra |
| `environments.<ENV>.deployment_sp.app_id / object_id / display_name` | deployment service principal | Entra app registration |
| `environments.<ENV>.connections.sqldb_control` | Fabric connection (SQL database in Fabric) used by pipeline Lookup / Stored procedure, auth = **Organizational account (OAuth 2.0)** | Manage connections and gateways → connection settings → id |
| `environments.<ENV>.connections.wh_gold` | Fabric connection (Warehouse) used by pipelines, auth = **Organizational account (OAuth 2.0)** | idem |
| `environments.<ENV>.connections.powerbi` | Power BI connection for the semantic model refresh activity: create it with **+ New** inside the refresh_sm_fuel activity settings (a "Power BI semantic models" connection made in Manage connections is the wrong kind) | pipeline JSON view → `externalReferences.connection`, or Manage connections → settings → id |
| `environments.<ENV>.connections.sm_fuel_fixed_identity` | cloud connection bound to `sm_fuel`: type **Azure Data Lake Storage Gen2**, server `https://onelake.dfs.fabric.microsoft.com`, path `/<workspace>/<wh_gold item>`, workspace identity or SP, **SSO off** | idem |
| `environments.<ENV>.sql.etl_principal_name` | display name of the identity that runs the procs (workspace identity name = REPORT-ENGINE workspace name) | derived |
| `environments.<ENV>.sql.test_user_a / test_user_b` | UPNs of the two RLS test users | Entra |
| `src/control-db/seed/control_seed_fuel.sql` `<OWNER_MASTERDATA>`, `<OWNER_FUEL>` | entity owners | Wheels |
| `src/fabric/report-engine/nb_migrate_control_tables` `source_table_path`, `COLUMN_MAP` | existing lakehouse control table and its columns | Trility |
| `environments.<ENV>.writeback.enabled` / `target_kind` | writeback on/off; `fabric_sqldb` (default) or `azure_sql` | your choice (DEV/QA on, PROD off by default) |
| `environments.<ENV>.writeback.server` / `database` | `auto` for the Fabric SQL database; for Azure SQL `<server>.database.windows.net` / `sqldb_writeback` | printed by `deploy/azure/deploy_writeback_hyperscale.sh` |
| `environments.<ENV>.writeback.identity_name` | database user for the notebook identity; empty = INGESTION-ENGINE workspace name (its workspace identity) | derived |
| `environments.<ENV>.writeback.extra_principal_name` | optional Entra user/group for interactive runs on Azure SQL | Entra |
| `environments.<ENV>.writeback.connections.notebook_workspace_identity` (`<ENV_CONN_WB_NOTEBOOK_WI_ID>`) | optional Fabric connection id of the `pl_writeback` Notebook activity (workspace identity); a placeholder does not block deployment | Manage connections and gateways |
| `environments.<ENV>.writeback.connections.onprem_sql_gateway` (`<ENV_CONN_WB_ONPREM_SQL_ID>`) | optional: SQL Server connection through the **on-premises data gateway** → enables `pl_writeback_copy`; while it is a placeholder the pipeline is not published | idem |
| `environments.<ENV>.writeback.azure_sql.*` (`subscription_id`, `resource_group`, `location`, `server_name`, `entra_admin_group_name`, `entra_admin_group_object_id`, `max_vcores`, `min_vcores`, `auto_pause_delay_minutes`, `client_ip`) | Hyperscale option only | Azure subscription / Entra |
| Key Vault secrets `wb-sp-tenant-id`, `wb-sp-client-id`, `wb-sp-client-secret` + notebook parameter `sp_key_vault_url` | only if the writeback notebook runs with `auth = service_principal` | Azure Key Vault |
| GitHub: environment variables `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`; runner label `fabric-vnet` | OIDC deployment | GitHub settings |
| Azure DevOps: service connection `sc-fabric-deploy`, environments `fabric-DEV` / `fabric-QA`, pool `fabric-vnet-pool` | ADO equivalent | Azure DevOps project settings |

After editing the config, run `python deploy/cicd/generate_parameter_files.py` and commit the regenerated `parameter.yml` files.
`deploy/cicd/deploy_items.py` refuses to deploy while a `<PLACEHOLDER>` remains for the target environment.

## B. Logical placeholders inside item definitions (replaced at deploy time)

Item definitions in `src/fabric` contain these values; `parameter.yml` replaces them per environment using fabric-cicd
dynamic variables (`$workspace.<name>.$items.<type>.<item>.$id`, `$sqlendpoint`, `$sqlendpointid`) or configured connection ids.
Registry in code: `deploy/common/placeholders.py`.

| Placeholder value | Name | Replaced with |
|---|---|---|
| `5ca1ab1e-0000-4000-8000-00000000e001` | P_WS_ENGINE | `$workspace.$id` (REPORT-ENGINE) |
| `5ca1ab1e-0000-4000-8000-00000000e002` | P_SQLDB_CONTROL_ID | `$workspace.<ENV>-Shared-REPORT-ENGINE.$items.SQLDatabase.sqldb_control.$id` |
| `5ca1ab1e-0000-4000-8000-00000000d001` | P_WS_DATA_STD | `$workspace.<ENV>-Shared-REPORT-DATA-STANDARD.$id` |
| `5ca1ab1e-0000-4000-8000-00000000d002` | P_WH_GOLD_ID | `$workspace.<ENV>-Shared-REPORT-DATA-STANDARD.$items.Warehouse.wh_gold.$id` |
| `5ca1ab1e-0000-4000-8000-00000000d003` | P_LHSC_SQLEP_ID | `$workspace.<ENV>-Shared-REPORT-DATA-STANDARD.$items.Lakehouse.lh_silver_sc.$sqlendpointid` |
| `wh-gold-endpoint.placeholder.datawarehouse.fabric.microsoft.com` | P_WH_ENDPOINT | `$workspace.<ENV>-Shared-REPORT-DATA-STANDARD.$items.Warehouse.wh_gold.$sqlendpoint` |
| `5ca1ab1e-0000-4000-8000-00000000b001` | P_WS_BI_STD | `$workspace.<ENV>-Shared-REPORT-BI-STANDARD.$id` |
| `5ca1ab1e-0000-4000-8000-00000000b002` | P_SM_FUEL_ID | `$workspace.<ENV>-Shared-REPORT-BI-STANDARD.$items.SemanticModel.sm_fuel.$id` |
| `5ca1ab1e-0000-4000-8000-00000000a001` | P_WS_INGESTION | `$workspace.$id` (demo folder) / `$workspace.<ENV>-Shared-INGESTION-ENGINE.$id` (shortcuts) |
| `5ca1ab1e-0000-4000-8000-00000000a002` | P_LH_SILVER_ID | `$items.Lakehouse.lh_silver.$id` (demo folder) / `$workspace.<ENV>-Shared-INGESTION-ENGINE.$items.Lakehouse.lh_silver.$id` |
| `5ca1ab1e-0000-4000-8000-0000000cc001` | P_CONN_SQLDB | `connections.sqldb_control` of the target env |
| `5ca1ab1e-0000-4000-8000-0000000cc002` | P_CONN_WH | `connections.wh_gold` |
| `5ca1ab1e-0000-4000-8000-0000000cc003` | P_CONN_PBI | `connections.powerbi` |
| `DEV-Shared-REPORT-ENGINE` (seed notebook parameter) | control workspace name | `<ENV>-Shared-REPORT-ENGINE` |
| `5ca1ab1e-0000-4000-8000-00000000a003` | P_LH_BRONZE_ID | `$items.Lakehouse.lh_bronze.$id` (demo folder) / `$workspace.<ENV>-Shared-INGESTION-ENGINE.$items.Lakehouse.lh_bronze.$id` (writeback folder) |
| `5ca1ab1e-0000-4000-8000-0000000cc004` | P_CONN_WB_NB | `writeback.connections.notebook_workspace_identity` (kept as is while unset) |
| `5ca1ab1e-0000-4000-8000-0000000cc005` | P_CONN_WB_ONPREM | `writeback.connections.onprem_sql_gateway` (unset → `pl_writeback_copy` is not published) |
| `wb-target-kind-placeholder` | P_WB_TARGET_KIND | `writeback.target_kind` (default of `pl_writeback`) |
| `wb-sql-server-placeholder` | P_WB_SERVER | `writeback.server` (`auto` or host) |
| `wb-sql-database-placeholder` | P_WB_DATABASE | `writeback.database` (`auto` or name) |

Same-workspace references use **native Git conventions**, which fabric-cicd handles automatically: the zero GUID
`00000000-0000-0000-0000-000000000000` as workspace id and the **logicalId** of the referenced item
(`7a1c0c01-0000-4000-8000-0000000000a2` = `pl_gold_wave`, `…a3` = `pl_gold_entity`, `…b1` = `nb_refresh_sql_endpoint`;
full list in each item’s `.platform`).

If someone edits a pipeline or the model in a Git-synced DEV workspace, real IDs can end up in Git.
`python deploy/cicd/check_placeholders.py` detects them (CI gate) and `--fix` swaps them back to placeholders.

## C. Manual one-time steps (no public API used by the kit)

1. Share `wh_gold` with `grp-fabric-<env>-sql-consumers`: **Read** only. Keep the presenter / engineers **out** of that group: `05_roles_and_grants.sql` DENIES it schema `sec`, and DENY wins over workspace Admin (error 373 on `sec.user_client`).
2. Grant **ReadAll** on `wh_gold` to the `sm_fuel` fixed identity (REPORT-BI-STANDARD workspace identity or SP).
3. Grant **ReadAll** on `lh_silver` to the REPORT-ENGINE workspace identity (it reads Silver through shortcuts).
4. Create the four Fabric connections per environment and paste their ids — types and auth in `docs/DEPLOYMENT.md` §4 (the Power BI refresh connection is created with **+ New** inside the `refresh_sm_fuel` activity).
5. Add `grp-fabric-<env>-fuel-readers` to the `ClientScope` role of `sm_fuel` after the first deployment.
6. Workspace monitoring: REPORT-ENGINE → Workspace settings → **Monitoring** → send data to the Eventhouse in this Monitoring Item → turn on data collection; INGESTION-ENGINE → same, **send to the Eventhouse in another Monitoring Item** (the REPORT-ENGINE one). Collection starts only when it is turned on — do it the evening before.
7. Writeback: in `pl_writeback`, Notebook activity → Settings → **Connection = workspace identity** of INGESTION-ENGINE (tenant
   setting “Service principals can call Fabric public APIs” on); commit the Git-synced JSON and run `check_placeholders.py --fix`.
8. Writeback grants: on Azure SQL you (or the deployment SP) must be in the server's Entra admin group to run the grant script;
   if a service principal must use `FROM EXTERNAL PROVIDER`, give the server identity Directory Readers (the kit avoids this by
   using `WITH SID` when signed in as a service principal). On SQL database in Fabric, `FROM EXTERNAL PROVIDER` needs the
   signed-in user in Directory Readers; the kit therefore uses `WITH SID` by default whenever bootstrap resolved the identity app id (override `WB_CREATE_USER_MODE=external_provider`).
9. Writeback on-premises (optional): create the SQL Server connection on the on-premises data gateway, paste its id into
   `writeback.connections.onprem_sql_gateway`, regenerate parameter files, redeploy.
10. Writeback schedule: `python deploy/cicd/set_writeback_schedule.py --env <ENV>` (created **disabled**; `--enable` after the demo).
11. Real Bronze: enable `delta.enableChangeDataFeed = true` on the source tables (Bronze framework owner) and register them in
    `wb.writeback_entity`; CDF records changes only from the version where it was enabled.
