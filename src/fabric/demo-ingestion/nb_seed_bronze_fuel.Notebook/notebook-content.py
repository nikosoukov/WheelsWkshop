# Fabric notebook source

# METADATA ********************

# META {
# META   "kernel_info": {
# META     "name": "synapse_pyspark"
# META   },
# META   "dependencies": {
# META     "lakehouse": {
# META       "default_lakehouse": "5ca1ab1e-0000-4000-8000-00000000a003",
# META       "default_lakehouse_name": "lh_bronze",
# META       "default_lakehouse_workspace_id": "5ca1ab1e-0000-4000-8000-00000000a001"
# META     }
# META   }
# META }

# MARKDOWN ********************

# # nb_seed_bronze_fuel - DEMO TENANT ONLY (synthetic, fictitious data)
# 
# Writes the demo **Bronze** table `lh_bronze.dbo.fuel_transaction` (key `transaction_id`) with **Delta change data
# feed on** (`delta.enableChangeDataFeed = true`) for the writeback demo (D10 / CHECK 9).
# 
# | batch | Delta commits | rows |
# |---|---|---|
# | `reset` | drop + create (version 0, empty) | 0 - also reset the target: `src/writeback-db/seed/reset_writeback_demo.sql` |
# | `1` | 1 insert commit | **50,000** transactions `BT-0000001 .. BT-0050000` over 90 days |
# | `mutate` | 3 commits: insert, update, delete | **30 new** (`BT-0050001 .. BT-0050030`), **120 updated amounts** (+1.00), **15 deleted** |
# 
# Expected writeback results: run 1 = 50,000 inserted; run 2 (after `mutate`) = 30 inserted / 120 updated /
# 15 soft-deleted; run 3 = 0 changes. Active rows after run 2 = 50,015.
# 
# Optional `fuel_transaction_changes` table: the same change rows materialised as a plain Delta table, the source of
# the low-code path `pl_writeback_copy` (a Copy activity cannot read the change data feed). At Wheels the partner's
# Silver already keeps every change row and plays this role. Values are generated and fictitious - not Wheels data.

# PARAMETERS CELL ********************

batch = "1"                                          # reset | 1 | mutate
seed = 7
n_rows = 50000
bronze_table = "lh_bronze.dbo.fuel_transaction"
changes_table = "lh_bronze.dbo.fuel_transaction_changes"   # low-code path only
write_change_table = True
window_end_utc = "2026-11-30 23:59:59"

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

import json

from pyspark.sql import functions as F

try:
    import notebookutils
except ImportError:
    notebookutils = None

spark.conf.set("spark.sql.session.timeZone", "UTC")
batch = str(batch).strip().lower()
seed = int(seed)
n_rows = int(n_rows)
write_change_table = str(write_change_table).strip().lower() in ("true", "1", "yes")

COLS = ["transaction_id", "card_number_masked", "vehicle_id", "driver_id", "merchant_id", "txn_ts",
        "gallons", "unit_price", "amount", "odometer", "product", "_ingested_at"]
PRODUCTS = ["Regular", "Midgrade", "Premium", "Diesel"]

# key sets of the "mutate" batch - deterministic and disjoint by construction
NEW_IDS = list(range(n_rows + 1, n_rows + 31))          # 30 new transactions
UPDATE_IDS = [400 * k + 7 for k in range(1, 121)]       # 120 amount corrections (+1.00)
DELETE_IDS = [3000 * k + 13 for k in range(1, 16)]      # 15 deletions
assert len(set(UPDATE_IDS)) == 120 and len(set(DELETE_IDS)) == 15
assert not set(UPDATE_IDS) & set(DELETE_IDS) and max(UPDATE_IDS + DELETE_IDS) <= n_rows


def tid(n: int) -> str:
    return f"BT-{n:07d}"


def in_list(ids: list) -> str:
    return ", ".join(f"'{tid(i)}'" for i in ids)


def table_exists(name: str) -> bool:
    try:
        spark.sql(f"DESCRIBE TABLE {name}")
        return True
    except Exception:  # noqa: BLE001
        return False


def create_bronze() -> None:
    spark.sql(f"""
        CREATE TABLE IF NOT EXISTS {bronze_table} (
            transaction_id     STRING NOT NULL,
            card_number_masked STRING,
            vehicle_id         STRING,
            driver_id          STRING,
            merchant_id        STRING,
            txn_ts             TIMESTAMP,
            gallons            DECIMAL(10,3),
            unit_price         DECIMAL(10,4),
            amount             DECIMAL(12,2),
            odometer           BIGINT,
            product            STRING,
            _ingested_at       TIMESTAMP)
        USING DELTA
        TBLPROPERTIES (delta.enableChangeDataFeed = true)""")


def current_version() -> int:
    return int(spark.sql(f"DESCRIBE HISTORY {bronze_table} LIMIT 1").first()["version"])


def generate(first_id: int, last_id: int):
    """Deterministic synthetic rows: every value derives from (transaction number, seed), not from partitioning."""
    def h(salt: int):
        return F.pmod(F.xxhash64(F.col("n"), F.lit(seed), F.lit(salt)), F.lit(1 << 30))

    end_epoch = F.unix_timestamp(F.lit(window_end_utc))
    return (spark.range(first_id, last_id + 1).withColumnRenamed("id", "n")
            .withColumn("transaction_id", F.format_string("BT-%07d", F.col("n")))
            .withColumn("card_number_masked", F.format_string("****-****-****-%04d", h(1) % 10000))
            .withColumn("vehicle_id", F.format_string("VH-%05d", h(2) % 2000 + 1))
            .withColumn("driver_id", F.format_string("DR-%05d", h(3) % 1500 + 1))
            .withColumn("merchant_id", F.format_string("MR-%04d", h(4) % 300 + 1))
            .withColumn("txn_ts", F.timestamp_seconds(end_epoch - h(5) % (90 * 86400)))
            .withColumn("gallons", ((h(6) % 35000 + 5000).cast("decimal(12,0)") / F.lit(1000)).cast("decimal(10,3)"))
            .withColumn("unit_price", ((h(7) % 18000 + 28000).cast("decimal(12,0)") / F.lit(10000)).cast("decimal(10,4)"))
            .withColumn("amount", F.round(F.col("gallons") * F.col("unit_price"), 2).cast("decimal(12,2)"))
            .withColumn("odometer", (h(8) % 150000 + 5000).cast("bigint"))
            .withColumn("product", F.element_at(F.array(*[F.lit(p) for p in PRODUCTS]), (h(9) % 4 + 1).cast("int")))
            .withColumn("_ingested_at", F.current_timestamp())
            .select(*COLS))


def change_summary(from_version: int) -> dict:
    cdf = spark.read.format("delta").option("readChangeFeed", "true").option("startingVersion", from_version).table(bronze_table)
    return {r["_change_type"]: r["count"] for r in cdf.groupBy("_change_type").count().collect()}


def append_change_table(from_version: int) -> int:
    """Low-code path source: change rows (no pre-images) in the staging shape of wb_stg.fuel_transaction."""
    ch = (spark.read.format("delta").option("readChangeFeed", "true").option("startingVersion", from_version).table(bronze_table)
          .where("_change_type != 'update_preimage'")
          .select(*[c for c in COLS if c != "_ingested_at"],
                  (F.col("_change_type") == "delete").alias("is_deleted"),
                  F.col("_change_type"),
                  F.col("_commit_version").alias("_bronze_version"),
                  F.col("_commit_timestamp").alias("_commit_ts")))
    ch.write.format("delta").mode("append").saveAsTable(changes_table)
    return ch.count()

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

result = {"batch": batch, "bronze_table": bronze_table}

if batch == "reset":
    spark.sql(f"DROP TABLE IF EXISTS {bronze_table}")
    spark.sql(f"DROP TABLE IF EXISTS {changes_table}")
    create_bronze()
    result.update(version=current_version(), rows=0,
                  next_step="reset the target too: src/writeback-db/seed/reset_writeback_demo.sql (watermark back to -1)")

elif batch == "1":
    create_bronze()
    existing = spark.table(bronze_table).count()
    if existing:
        raise ValueError(f"{bronze_table} already has {existing} rows. Run batch=reset first "
                         "(and src/writeback-db/seed/reset_writeback_demo.sql on the target).")
    v_before = current_version()
    generate(1, n_rows).write.format("delta").mode("append").saveAsTable(bronze_table)
    result.update(version=current_version(), rows=spark.table(bronze_table).count(), changes=change_summary(v_before + 1))
    if write_change_table:
        result["change_table_rows_appended"] = append_change_table(v_before + 1)

elif batch == "mutate":
    if not table_exists(bronze_table):
        raise ValueError("Bronze table missing - run batch=1 first")
    rows = spark.table(bronze_table).count()
    already = spark.table(bronze_table).where(F.col("transaction_id") == tid(NEW_IDS[0])).count()
    if already or rows != n_rows:
        raise ValueError(f"mutate expects exactly {n_rows} rows and no {tid(NEW_IDS[0])} (found {rows} rows, "
                         f"new key present={bool(already)}). It was already applied - use batch=reset, then 1, then mutate.")
    v_before = current_version()
    # commit 1: 30 new transactions
    generate(NEW_IDS[0], NEW_IDS[-1]).write.format("delta").mode("append").saveAsTable(bronze_table)
    # commit 2: 120 amount corrections -> CDF update_preimage + update_postimage
    spark.sql(f"""UPDATE {bronze_table}
                  SET amount = CAST(amount + 1.00 AS DECIMAL(12,2)), _ingested_at = current_timestamp()
                  WHERE transaction_id IN ({in_list(UPDATE_IDS)})""")
    # commit 3: 15 deletions -> CDF delete
    spark.sql(f"DELETE FROM {bronze_table} WHERE transaction_id IN ({in_list(DELETE_IDS)})")
    summary = change_summary(v_before + 1)
    expected = {"insert": 30, "update_preimage": 120, "update_postimage": 120, "delete": 15}
    if summary != expected:
        print(f"WARNING change feed summary {summary} differs from {expected}")
    result.update(version=current_version(), rows=spark.table(bronze_table).count(), changes=summary,
                  updated_keys_sample=[tid(i) for i in UPDATE_IDS[:3]], deleted_keys_sample=[tid(i) for i in DELETE_IDS[:3]])
    if write_change_table:
        result["change_table_rows_appended"] = append_change_table(v_before + 1)

else:
    raise ValueError("batch must be reset, 1 or mutate")

spark.sql(f"DESCRIBE HISTORY {bronze_table}").select("version", "timestamp", "operation").orderBy("version").show(truncate=False)
print(json.dumps(result, indent=2, default=str))

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

if notebookutils is not None:
    notebookutils.notebook.exit(json.dumps(result, default=str))

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }
