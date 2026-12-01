# Architecture — Fuel domain end to end (illustrative)

## 1. Workspaces and tiers ({ENV} = DEV | QA | PROD)

```mermaid
flowchart LR
    subgraph SHARED["Shared engines and data"]
        MIR["{ENV}-Shared-MIRRORED-DATA<br/>mirrors, API landing (existing)"]
        ING["{ENV}-Shared-INGESTION-ENGINE<br/>Bronze/Silver lakehouses + metadata framework<br/>lh_silver, lh_bronze (demo stand-ins)<br/>sqldb_writeback + pl_writeback (writeback)"]
        ENG["{ENV}-Shared-REPORT-ENGINE<br/>sqldb_control (ctl)<br/>pl_gold_orchestrator / wave / entity<br/>nb_refresh_sql_endpoint"]
    end
    subgraph STD["Standard tier"]
        DSTD["{ENV}-Shared-REPORT-DATA-STANDARD<br/>wh_gold (schemas per domain)<br/>lh_silver_sc (read-only table shortcuts)"]
        BSTD["{ENV}-Shared-REPORT-BI-STANDARD<br/>sm_fuel (Direct Lake on OneLake)<br/>+ all non-regulated domain models + reports"]
    end
    subgraph REG["Regulated tier (created empty)"]
        DREG["{ENV}-Shared-REPORT-DATA-REGULATED"]
        BREG["{ENV}-Shared-REPORT-BI-REGULATED"]
    end
    ING -- "OneLake shortcuts (Tables/dbo/*)" --> DSTD
    ENG -- "EXEC procs (connection, workspace identity)" --> DSTD
    ENG -- "refreshMetadata (REST)" --> DSTD
    DSTD -- "Direct Lake on OneLake (fixed identity, SSO off)" --> BSTD
    DSTD -. "reviewed MasterData shortcut" .-> DREG
    DREG --> BREG
    MIR -. "shortcut per env (API data)" .-> DSTD
```

Design rules
- `lh_silver_sc` **must** live in the same workspace as `wh_gold`: three-part-name T-SQL works only between items of one workspace.
- One Gold warehouse **per tier**, one **schema per domain** (`masterdata`, `fuel`, `rpt_fuel`, …) + technical schemas (`stg`, `etl`, `dq`, `sec`).
- Business users: Viewer on REPORT-BI-STANDARD only. SQL-tool users: item Read on `wh_gold` + `SELECT` on `rpt_fuel` only. Nobody in the business gets ReadAll/OneLake on Gold.

## 2. Control plane vs data plane

```mermaid
flowchart TB
    subgraph CP["Control plane - sqldb_control (Fabric SQL database, schema ctl)"]
        E["ctl.entity / entity_dependency / entity_source"]
        R["ctl.silver_readiness<br/>(written by Bronze->Silver framework)"]
        RUN["ctl.run / ctl.run_step"]
        P["procs: usp_run_start, usp_get_max_wave, usp_get_wave_entities,<br/>usp_step_can_run, usp_step_start, usp_step_end, usp_run_end"]
    end
    subgraph ORCH["Orchestration - REPORT-ENGINE pipelines"]
        O["pl_gold_orchestrator"] --> NB["nb_refresh_sql_endpoint"]
        NB --> W["pl_gold_wave (ForEach wave, sequential)"]
        W --> EN["pl_gold_entity (ForEach entity, parallel x8)"]
    end
    subgraph DP["Data plane - wh_gold (Fabric Warehouse)"]
        SP["masterdata.* / fuel.* procs<br/>(1 atomic unit per entity)"]
        WM["etl.watermark (append-only)<br/>etl.load_log"]
        DQ["dq.check_result / dq.quarantine_fuel_txn"]
        G["Gold tables + rpt_fuel views + RLS (sec.*)"]
    end
    O -- "Lookup" --> P
    EN -- "can_run? / step start / step end" --> P
    EN -- "EXEC target_proc @run_id" --> SP
    SP --> G
    SP --> WM
    SP --> DQ
    NB -- "POST refreshMetadata (LRO)" --> SQLEP["lh_silver_sc SQL analytics endpoint"]
    SQLEP --> SP
```

- **Control plane** knows *what* to run, in which order, and what happened (runs, steps, blocking, readiness).
- **Data plane** knows *how* to load each entity and keeps its own watermark in the same transaction as the data.

## 3. DAG waves (Fuel domain)

```mermaid
flowchart LR
    subgraph W1["Wave 1 (parallel)"]
        C["masterdata.dim_client<br/>SCD1"]
        D["masterdata.dim_driver<br/>SCD1 + DDM"]
        M["masterdata.dim_merchant<br/>SCD1 (CTAS rebuild option)"]
    end
    subgraph W2["Wave 2"]
        V["masterdata.dim_vehicle<br/>SCD2"]
    end
    subgraph W3["Wave 3"]
        F["fuel.fact_fuel_txn<br/>incremental + DQ gate"]
    end
    subgraph W4["Wave 4"]
        A["fuel.fact_asset_snapshot<br/>changed-key set (3 sources)"]
    end
    C --> V
    V --> F
    D --> F
    M --> F
    C --> F
    V --> A
    F --> A
```

Failure semantics: if `dim_vehicle` fails, `usp_step_end` marks `fact_fuel_txn` and `fact_asset_snapshot` **Blocked**; `dim_client`, `dim_driver`, `dim_merchant` are unaffected; the run ends **Failed**.

## 4. One entity load = one atomic unit

```mermaid
sequenceDiagram
    participant PL as pl_gold_entity
    participant CTL as sqldb_control
    participant WH as wh_gold proc
    PL->>CTL: usp_step_can_run(run, entity)
    alt can_run = 1
        PL->>CTL: usp_step_start
        PL->>WH: EXEC <target_proc> @run_id
        Note over WH: BEGIN TRAN<br/>read watermark (MAX)<br/>stage window (latest post-image per key)<br/>DQ gate / MERGE / SCD2<br/>INSERT new watermark<br/>TRUNCATE stg, INSERT load_log<br/>COMMIT (or ROLLBACK + THROW)
        alt success
            PL->>CTL: usp_step_end Succeeded (rows)
        else failure
            PL->>CTL: usp_step_end Failed -> downstream Blocked
        end
    else cannot run
        PL->>CTL: usp_step_end Blocked / Skipped (reason)
    end
```

## 5. Security once, as data

```mermaid
flowchart LR
    UC["wh_gold.sec.user_client<br/>(user_upn, client_bk)"]
    UC --> RLS["sec.fn_client_filter + client_scope_policy<br/>USER_NAME() - fact_fuel_txn, fact_asset_snapshot,<br/>dim_vehicle, dim_client"]
    UC --> MR["sm_fuel role ClientScope<br/>USERPRINCIPALNAME() via sec_user_client"]
    RLS --> SQLU["SQL tools: rpt_fuel views only"]
    MR --> PBI["Power BI reports (Viewers)"]
    FI["Fixed identity (workspace identity / SP)<br/>ReadAll on wh_gold, SSO off"] --> MR
```

## 6. Deployment

```mermaid
flowchart LR
    GIT["Git main"] --> B["Build: lint + dotnet build -> dacpacs"]
    B --> DEV["DEV: resolve IDs -> SqlPackage (wh_gold, sqldb_control, sqldb_writeback) -> fabric-cicd (BI, ENGINE, writeback) -> smoke tests"]
    DEV --> AP{"Approval"}
    AP --> QA["QA: same artifacts, parameter.yml QA values -> smoke tests"]
    QA -.-> PROD["PROD (same pattern, separate approval)"]
```

Runners/agents for DEV/QA/PROD deployments sit inside the approved VNet when workspace private links are enabled.

## 7. Writeback Bronze → SQL database (D10)

```mermaid
flowchart LR
    BR["lh_bronze.dbo.fuel_transaction<br/>Delta + change data feed"] -->|"readChangeFeed<br/>startingVersion = watermark + 1"| NB["nb_writeback_bronze_to_sql<br/>(pl_writeback)"]
    NB -->|"1 watermark (Spark connector)"| WM
    NB -->|"3 truncate + bulk insert"| STG["wb_stg.fuel_transaction"]
    NB -->|"4 EXEC (JDBC, Entra token)"| PROC["wb.usp_merge_fuel_transaction<br/>BEGIN TRAN · MERGE · watermark · run log · COMMIT"]
    STG --> PROC
    PROC --> T["wb.fuel_transaction<br/>is_deleted, row_hash, _bronze_version"]
    PROC --> WM["wb.writeback_watermark"]
    PROC --> RL["wb.writeback_run"]
    subgraph TARGETS["Same dacpac (sqldb_writeback)"]
        F["SQL database in Fabric (default)"]
        H["Azure SQL Database Hyperscale (option)"]
        O["SQL Server on premises (pl_writeback_copy, gateway)"]
    end
    T -.-> TARGETS
```

The watermark lives in the target and moves only inside the MERGE transaction: a failed run changes nothing and the next run
re-reads the same Bronze versions. Details and expected numbers: `docs/WRITEBACK.md`.

