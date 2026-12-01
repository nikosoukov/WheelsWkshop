# Fabric notebook source

# METADATA ********************

# META {
# META   "kernel_info": {
# META     "name": "synapse_pyspark"
# META   },
# META   "dependencies": {
# META     "lakehouse": {
# META       "default_lakehouse": "5ca1ab1e-0000-4000-8000-00000000a002",
# META       "default_lakehouse_name": "lh_silver",
# META       "default_lakehouse_workspace_id": "5ca1ab1e-0000-4000-8000-00000000a001"
# META     }
# META   }
# META }

# MARKDOWN ********************

# # nb_seed_silver_fuel - DEMO TENANT ONLY (synthetic, fictitious data)
# 
# Writes the Fuel **Silver** tables into `lh_silver` exactly the way the Bronze->Silver framework lands them:
# append-only change rows with CDC audit columns `_change_type` (`insert`, `update_preimage`,
# `update_postimage`, `delete`), `_commit_version`, `_commit_timestamp`, `_is_deleted`
# (pre- AND post-images are kept; deletes are soft).
# 
# | batch | what it writes |
# |---|---|
# | `1` | initial load: 25 clients, ~2,000 vehicles, ~1,500 drivers, ~300 merchants, ~50,000 transactions over 90 days, odometer readings |
# | `2` | new transactions; SCD2 trigger (vehicle attribute changes, pre+post images); **odometer-only** change for 40 vehicles whose vehicle row did NOT change (source `telematics`); 3 deleted transactions; 2 corrected transactions; 5 transactions for a **late-arriving** vehicle `VH-90001` that has no vehicle row yet |
# | `late` | delivers the late vehicle row `VH-90001` (the fact load then re-keys -1 -> real key) |
# | `bad` | rows that fail DQ: NULL business key, negative gallons, unknown merchant, duplicate key in one batch (+30 good rows) |
# 
# All names, VINs, people and places are fictitious and generated. Not Wheels data.

# PARAMETERS CELL ********************

batch = "1"                 # 1 | 2 | late | bad
seed = 42
reset = False               # batch 1 only: drop and recreate the Silver tables
n_clients = 25
n_vehicles = 2000
n_drivers = 1500
n_merchants = 300
n_txn = 50000
days = 90
silver_schema_enabled = True
schema_name = "dbo"
update_readiness = True     # TEMPLATE call to sqldb_control ctl.usp_set_silver_readiness
control_workspace_name = "DEV-Shared-REPORT-ENGINE"
control_database_name = "sqldb_control"

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

import random
import string
from datetime import datetime, timedelta, timezone
from decimal import Decimal, ROUND_HALF_UP

import requests
from pyspark.sql import functions as F
from pyspark.sql.window import Window
from pyspark.sql.types import (BooleanType, DateType, DecimalType, IntegerType, LongType, StringType,
                               StructField, StructType, TimestampType)

try:
    import notebookutils
except ImportError:
    notebookutils = None

spark.conf.set("spark.sql.session.timeZone", "UTC")

AUDIT = [StructField("_change_type", StringType()), StructField("_commit_version", LongType()),
         StructField("_commit_timestamp", TimestampType()), StructField("_is_deleted", BooleanType())]
SCHEMAS = {
    "client": StructType([StructField("client_bk", StringType()), StructField("client_name", StringType()),
                          StructField("industry", StringType()), StructField("hq_state", StringType()),
                          StructField("account_tier", StringType()), StructField("onboarded_date", DateType())] + AUDIT),
    "vehicle": StructType([StructField("vehicle_bk", StringType()), StructField("client_bk", StringType()),
                           StructField("vin", StringType()), StructField("make", StringType()),
                           StructField("model", StringType()), StructField("model_year", IntegerType()),
                           StructField("fuel_type", StringType()), StructField("status", StringType())] + AUDIT),
    "driver": StructType([StructField("driver_bk", StringType()), StructField("client_bk", StringType()),
                          StructField("driver_name", StringType()), StructField("license_state", StringType())] + AUDIT),
    "merchant": StructType([StructField("merchant_bk", StringType()), StructField("merchant_name", StringType()),
                            StructField("brand", StringType()), StructField("city", StringType()),
                            StructField("state", StringType()), StructField("is_in_network", BooleanType())] + AUDIT),
    "fuel_transaction": StructType([StructField("fuel_txn_bk", StringType()), StructField("card_number_masked", StringType()),
                                    StructField("vehicle_bk", StringType()), StructField("driver_bk", StringType()),
                                    StructField("merchant_bk", StringType()), StructField("txn_ts", TimestampType()),
                                    StructField("gallons", DecimalType(9, 3)), StructField("unit_price", DecimalType(9, 4)),
                                    StructField("amount", DecimalType(12, 2)), StructField("odometer", IntegerType()),
                                    StructField("product", StringType())] + AUDIT),
    "odometer_reading": StructType([StructField("vehicle_bk", StringType()), StructField("reading_ts", TimestampType()),
                                    StructField("odometer", IntegerType()), StructField("source", StringType())] + AUDIT),
}
TABLES = list(SCHEMAS)


def tname(t: str) -> str:
    return f"{schema_name}.{t}" if silver_schema_enabled else t


def table_exists(t: str) -> bool:
    return spark.catalog.tableExists(tname(t))


def next_version(t: str) -> int:
    if not table_exists(t):
        return 1
    v = spark.table(tname(t)).agg(F.max("_commit_version")).collect()[0][0]
    return int(v or 0) + 1


def append(t: str, rows: list, version: int, ts: datetime) -> int:
    """rows = list of (attr tuple, change_type, is_deleted)."""
    if not rows:
        return 0
    data = [tuple(attrs) + (ct, version, ts, deleted) for attrs, ct, deleted in rows]
    df = spark.createDataFrame(data, SCHEMAS[t])
    df.write.format("delta").mode("append").saveAsTable(tname(t))
    print(f"  {tname(t):<28} +{len(data):>6} rows  version={version}")
    return len(data)


def latest(t: str, key: str):
    """Current (latest post-image, not deleted) rows of a Silver change table."""
    df = spark.table(tname(t)).where(F.col("_change_type").isin("insert", "update_postimage", "delete"))
    w = Window.partitionBy(key).orderBy(F.col("_commit_version").desc())
    return (df.withColumn("_rn", F.row_number().over(w)).where("_rn = 1")
              .where((F.col("_change_type") != "delete") & (~F.coalesce(F.col("_is_deleted"), F.lit(False))))
              .drop("_rn"))


def money(x: float, q: str) -> Decimal:
    return Decimal(str(x)).quantize(Decimal(q), rounding=ROUND_HALF_UP)


NOW = datetime.now(timezone.utc).replace(tzinfo=None, microsecond=0)
START = NOW - timedelta(days=days)
print(f"batch={batch} seed={seed} now(UTC)={NOW}")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

# ---------- deterministic synthetic master data (fictitious) ----------
STATES = ["IL", "WI", "IN", "MI", "OH", "MN", "IA", "MO", "TX", "GA", "NC", "PA", "NY", "CA", "AZ"]
CITIES = {"IL": ["Schaumburg", "Naperville", "Joliet", "Peoria"], "WI": ["Madison", "Green Bay"], "IN": ["Gary", "Fort Wayne"],
          "MI": ["Lansing", "Grand Rapids"], "OH": ["Toledo", "Dayton"], "MN": ["Rochester", "Duluth"], "IA": ["Ames", "Davenport"],
          "MO": ["Springfield", "Columbia"], "TX": ["Plano", "Waco"], "GA": ["Macon", "Augusta"], "NC": ["Durham", "Cary"],
          "PA": ["Erie", "Scranton"], "NY": ["Albany", "Utica"], "CA": ["Fresno", "Modesto"], "AZ": ["Tempe", "Mesa"]}
INDUSTRIES = ["Field Services", "Utilities", "Pharma Sales", "Food Distribution", "Telecom", "Construction", "Healthcare"]
TIERS = ["Enterprise", "Mid-Market", "Strategic"]
CLIENT_WORDS = ["Lakeshore", "Prairie", "Summit", "Harbor", "Cedar", "Ironwood", "Bluewater", "Granite", "Maple", "Redwood",
                "Silverline", "Northfield", "Riverstone", "Oakbridge", "Pinecrest", "Clearview", "Westgate", "Brightpath",
                "Stonebrook", "Fairhaven", "Kingsley", "Larkspur", "Meridian", "Copperleaf", "Driftwood"]
MAKES = {"Ford": ["Transit", "F-150", "Escape"], "Chevrolet": ["Silverado", "Express", "Equinox"], "Toyota": ["Camry", "RAV4", "Tacoma"],
         "Ram": ["ProMaster", "1500"], "Nissan": ["NV200", "Rogue"], "Honda": ["CR-V", "Accord"]}
FUEL_TYPES = ["Gasoline"] * 6 + ["Diesel"] * 2 + ["Hybrid", "E85"]
PRODUCT = {"Gasoline": "Unleaded Regular", "Hybrid": "Unleaded Regular", "Diesel": "Diesel", "E85": "E85"}
BASE_PRICE = {"Unleaded Regular": 3.25, "Diesel": 3.95, "E85": 2.85}
FIRST = ["Alex", "Jordan", "Taylor", "Morgan", "Casey", "Riley", "Jamie", "Avery", "Quinn", "Drew", "Parker", "Reese", "Skyler", "Rowan"]
LAST = ["Rivera", "Nguyen", "Patel", "Kowalski", "Schmidt", "Okafor", "Lindqvist", "Moreau", "Tanaka", "Haddad", "Novak", "Brennan"]
BRANDS = ["Prairie Fuel", "Lakeside Gas", "Northstar Petro", "Midway Fuel Stop", "Riverbend Energy", "Summit Gas", "Crossroads Fuel"]
VIN_CHARS = "ABCDEFGHJKLMNPRSTUVWXYZ0123456789"


def gen_master(rng: random.Random):
    clients = []
    for i in range(1, n_clients + 1):
        st = rng.choice(STATES)
        clients.append((f"CL-{i:04d}", f"{CLIENT_WORDS[(i - 1) % len(CLIENT_WORDS)]} Fleet Co. (fictitious)",
                        rng.choice(INDUSTRIES), st, rng.choice(TIERS), (START - timedelta(days=rng.randint(200, 3000))).date()))
    client_bks = [c[0] for c in clients]
    weights = [rng.randint(1, 10) for _ in client_bks]
    vehicles, vprofile = [], {}
    for i in range(1, n_vehicles + 1):
        make = rng.choice(list(MAKES))
        ft = rng.choice(FUEL_TYPES)
        vbk = f"VH-{i:05d}"
        cbk = rng.choices(client_bks, weights)[0]
        vehicles.append((vbk, cbk, "".join(rng.choice(VIN_CHARS) for _ in range(17)), make, rng.choice(MAKES[make]),
                         rng.randint(2015, 2026), ft, rng.choices(["active", "in_shop", "retired"], [95, 4, 1])[0]))
        vprofile[vbk] = {"client": cbk, "fuel": ft, "start_odo": rng.randint(5000, 120000), "daily": rng.randint(30, 120)}
    drivers = []
    for i in range(1, n_drivers + 1):
        drivers.append((f"DR-{i:05d}", rng.choices(client_bks, weights)[0], f"{rng.choice(FIRST)} {rng.choice(LAST)}",
                        rng.choice(STATES)))
    merchants = []
    for i in range(1, n_merchants + 1):
        st = rng.choice(STATES)
        brand = rng.choice(BRANDS)
        merchants.append((f"MR-{i:04d}", f"{brand} #{i:04d}", brand, rng.choice(CITIES[st]), st, rng.random() < 0.8))
    return clients, vehicles, vprofile, drivers, merchants


def odometer_at(p: dict, ts: datetime) -> int:
    return int(p["start_odo"] + p["daily"] * max((ts - START).total_seconds(), 0) / 86400)


def make_txn(rng, bk, vbk, p, drivers_by_client, merchants, ts, in_network_ids):
    product = PRODUCT[p["fuel"]]
    gallons = rng.uniform(8, 32) if product != "Diesel" else rng.uniform(15, 45)
    mbk = rng.choice(merchants)[0]
    price = BASE_PRICE[product] + rng.uniform(-0.25, 0.25) + (0.0 if mbk in in_network_ids else 0.18)
    g = money(gallons, "0.001")
    up = money(price, "0.0001")
    amt = money(float(g) * float(up), "0.01")
    drv = rng.choice(drivers_by_client.get(p["client"]) or [("DR-00001",)])[0]
    return (bk, f"**** **** **** {rng.randint(0, 9999):04d}", vbk, drv, mbk, ts, g, up, amt, odometer_at(p, ts), product)

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

base_rng = random.Random(seed)
clients, vehicles, vprofile, drivers, merchants = gen_master(base_rng)
drivers_by_client = {}
for d in drivers:
    drivers_by_client.setdefault(d[1], []).append(d)
in_network_ids = {m[0] for m in merchants if m[5]}
written = {}

if batch == "1":
    if any(table_exists(t) for t in TABLES):
        if not reset:
            raise RuntimeError("Silver tables already exist. Use reset=True to rebuild batch 1 (drops lh_silver tables).")
        for t in TABLES:
            spark.sql(f"DROP TABLE IF EXISTS {tname(t)}")
    rng = random.Random(seed + 1)
    txns = []
    for i in range(1, n_txn + 1):
        vbk = vehicles[rng.randrange(len(vehicles))][0]
        ts = START + timedelta(seconds=rng.randint(0, days * 86400 - 3600))
        txns.append(make_txn(rng, f"FT-{i:07d}", vbk, vprofile[vbk], drivers_by_client, merchants, ts, in_network_ids))
    readings = []
    for vbk, p in vprofile.items():
        for back in (80, 50, 20):
            ts = NOW - timedelta(days=back, hours=rng.randint(0, 23))
            readings.append((vbk, ts, odometer_at(p, ts), "service"))
    for t, rows in (("client", clients), ("vehicle", vehicles), ("driver", drivers), ("merchant", merchants),
                    ("fuel_transaction", txns), ("odometer_reading", readings)):
        written[t] = append(t, [(r, "insert", False) for r in rows], 1, NOW)

elif batch == "2":
    rng = random.Random(seed + 2)
    cur_vehicle = {r["vehicle_bk"]: r for r in latest("vehicle", "vehicle_bk").collect()}
    all_vbks = sorted(cur_vehicle)
    changed = rng.sample(all_vbks, 25)
    odo_only = rng.sample([v for v in all_vbks if v not in changed], 40)

    # 1) SCD2 trigger: pre- and post-images for 25 vehicles (status flip; 5 also change fuel type)
    rows = []
    for n, vbk in enumerate(changed):
        r = cur_vehicle[vbk]
        old = (r["vehicle_bk"], r["client_bk"], r["vin"], r["make"], r["model"], r["model_year"], r["fuel_type"], r["status"])
        new_status = "in_shop" if r["status"] == "active" else "active"
        new_fuel = ("Hybrid" if r["fuel_type"] != "Hybrid" else "Gasoline") if n < 5 else r["fuel_type"]
        new = old[:6] + (new_fuel, new_status)
        rows += [(old, "update_preimage", False), (new, "update_postimage", False)]
    written["vehicle"] = append("vehicle", rows, next_version("vehicle"), NOW)

    # prior max odometer per vehicle (readings + transactions)
    prev = {r[0]: r[1] for r in spark.table(tname("fuel_transaction")).groupBy("vehicle_bk").agg(F.max("odometer")).collect()}
    for r in spark.table(tname("odometer_reading")).groupBy("vehicle_bk").agg(F.max("odometer")).collect():
        prev[r[0]] = max(prev.get(r[0]) or 0, r[1] or 0)

    # 2) odometer-only change: vehicle row untouched, no new transactions
    odo_rows = []
    for vbk in odo_only:
        odo_rows.append(((vbk, NOW - timedelta(hours=rng.randint(1, 6)), int((prev.get(vbk) or 0) + rng.randint(500, 1500)), "telematics"), "insert", False))
    written["odometer_reading"] = append("odometer_reading", odo_rows, next_version("odometer_reading"), NOW)

    # 3) new transactions (last 24h) - never for odometer-only vehicles
    txn_rows, eligible = [], [v for v in all_vbks if v not in set(odo_only)]
    for i in range(1, 1501):
        vbk = rng.choice(eligible)
        ts = NOW - timedelta(seconds=rng.randint(60, 86400))
        t = list(make_txn(rng, f"FT-{1000000 + i:07d}", vbk, vprofile.get(vbk, vprofile["VH-00001"]),
                          drivers_by_client, merchants, ts, in_network_ids))
        t[9] = int((prev.get(vbk) or 0) + rng.randint(150, 450))
        txn_rows.append((tuple(t), "insert", False))
    # 4) late-arriving vehicle VH-90001: transactions BEFORE its vehicle row exists
    late_profile = {"client": "CL-0001", "fuel": "Gasoline", "start_odo": 1000, "daily": 50}
    for i in range(1, 6):
        ts = NOW - timedelta(hours=i)
        txn_rows.append((make_txn(rng, f"FT-{1900000 + i:07d}", "VH-90001", late_profile, drivers_by_client, merchants, ts, in_network_ids), "insert", False))
    # 5) deletes (soft) and corrections (pre+post images) of existing transactions
    cur_txn = {r["fuel_txn_bk"]: r for r in latest("fuel_transaction", "fuel_txn_bk")
               .where(F.col("fuel_txn_bk").isin("FT-0000101", "FT-0000202", "FT-0000303", "FT-0000404", "FT-0000505")).collect()}
    cols = ["fuel_txn_bk", "card_number_masked", "vehicle_bk", "driver_bk", "merchant_bk", "txn_ts", "gallons", "unit_price", "amount", "odometer", "product"]
    for bk in ("FT-0000101", "FT-0000202", "FT-0000303"):
        if bk in cur_txn:
            txn_rows.append((tuple(cur_txn[bk][c] for c in cols), "delete", True))
    for bk in ("FT-0000404", "FT-0000505"):
        if bk in cur_txn:
            old = tuple(cur_txn[bk][c] for c in cols)
            g = money(float(old[6]) + 1.5, "0.001")
            new = old[:6] + (g, old[7], money(float(g) * float(old[7]), "0.01")) + old[9:]
            txn_rows += [(old, "update_preimage", False), (new, "update_postimage", False)]
    written["fuel_transaction"] = append("fuel_transaction", txn_rows, next_version("fuel_transaction"), NOW)
    print(f"changed vehicles (SCD2): {changed[:5]}...  odometer-only vehicles: {odo_only[:5]}...")

elif batch == "late":
    row = (("VH-90001", "CL-0001", "1FTLATE0ARRIVED01", "Ford", "Transit", 2025, "Gasoline", "active"), "insert", False)
    written["vehicle"] = append("vehicle", [row], next_version("vehicle"), NOW)

elif batch == "bad":
    rng = random.Random(seed + 9)
    rows = []
    for i in range(1, 31):   # 30 good rows
        vbk = vehicles[rng.randrange(len(vehicles))][0]
        rows.append((make_txn(rng, f"FT-{9000000 + i:07d}", vbk, vprofile[vbk], drivers_by_client, merchants, NOW - timedelta(minutes=i), in_network_ids), "insert", False))
    vbk = "VH-00010"
    for i in range(1, 3):    # NULL business key
        t = list(make_txn(rng, None, vbk, vprofile[vbk], drivers_by_client, merchants, NOW - timedelta(minutes=40 + i), in_network_ids))
        rows.append((tuple(t), "insert", False))
    for i in range(1, 4):    # negative gallons
        t = list(make_txn(rng, f"FT-{9100000 + i:07d}", vbk, vprofile[vbk], drivers_by_client, merchants, NOW - timedelta(minutes=50 + i), in_network_ids))
        t[6] = money(-5.0, "0.001"); t[8] = money(-5.0 * float(t[7]), "0.01")
        rows.append((tuple(t), "insert", False))
    for i in range(1, 4):    # unknown merchant
        t = list(make_txn(rng, f"FT-{9200000 + i:07d}", vbk, vprofile[vbk], drivers_by_client, merchants, NOW - timedelta(minutes=60 + i), in_network_ids))
        t[4] = "MR-9999"
        rows.append((tuple(t), "insert", False))
    dup = make_txn(rng, "FT-9300001", vbk, vprofile[vbk], drivers_by_client, merchants, NOW - timedelta(minutes=70), in_network_ids)
    rows += [(dup, "insert", False), (dup, "insert", False)]   # duplicate key in ONE batch (same commit version)
    written["fuel_transaction"] = append("fuel_transaction", rows, next_version("fuel_transaction"), NOW)
else:
    raise ValueError("batch must be 1, 2, late or bad")

print("written:", written)

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }

# CELL ********************

# TEMPLATE: tell the control plane that Silver is ready through NOW (what the Bronze->Silver
# framework does on success). If this cell fails in your tenant, run
# src/control-db/seed/demo_mark_silver_ready.sql against sqldb_control instead.
def fabric_get(path: str) -> dict:
    r = requests.get(f"https://api.fabric.microsoft.com/v1/{path}",
                     headers={"Authorization": f"Bearer {notebookutils.credentials.getToken('pbi')}"}, timeout=60)
    r.raise_for_status()
    return r.json()


def sql_token() -> str:
    for audience in ("sql", "https://database.windows.net/"):
        try:
            return notebookutils.credentials.getToken(audience)
        except Exception:
            continue
    raise RuntimeError("No SQL token available from notebookutils.")


if update_readiness and notebookutils is not None:
    try:
        ws = next(w for w in fabric_get("workspaces")["value"] if w["displayName"] == control_workspace_name)
        db = next(d for d in fabric_get(f"workspaces/{ws['id']}/sqlDatabases")["value"] if d["displayName"] == control_database_name)
        server = db["properties"]["serverFqdn"].split(",")[0]
        jvm = spark._sc._gateway.jvm
        props = jvm.java.util.Properties()
        props.setProperty("accessToken", sql_token())
        conn = jvm.java.sql.DriverManager.getConnection(
            f"jdbc:sqlserver://{server}:1433;database={db['properties']['databaseName']};encrypt=true;loginTimeout=60", props)
        try:
            stmt = conn.prepareCall("{call ctl.usp_set_silver_readiness(?, ?, ?)}")
            for t in TABLES:
                stmt.setString(1, f"lh_silver.{schema_name}.{t}")
                stmt.setString(2, NOW.strftime("%Y-%m-%d %H:%M:%S"))   # UTC, implicit conversion to datetime2
                stmt.setString(3, f"seed-batch-{batch}")
                stmt.execute()
            print(f"Silver readiness set to {NOW} for {len(TABLES)} tables in {control_database_name}.")
        finally:
            conn.close()
    except Exception as exc:  # template: never fail the seed because of the control-plane call
        print(f"WARNING readiness not updated ({exc}). Run src/control-db/seed/demo_mark_silver_ready.sql instead.")

# METADATA ********************

# META {
# META   "language": "python",
# META   "language_group": "synapse_pyspark"
# META }
