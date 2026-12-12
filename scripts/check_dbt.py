"""Snowflake half of scripts/check-dbt-models.sh. Run that script, not this file.

  snapshot <file>         after a build: checks row counts, contracts, margins, personal
                          data and ownership in my dev gold schema, then saves a
                          fingerprint (HASH_AGG) of every fact table to <file>
  compare <file> <label>  fingerprints the facts again and compares with <file>
  reporter                after a prod build: REPORTER reads gold and is refused silver

Signs in as LAPTOP_ADMIN with my AWS session (workload identity, no password) and works
as TRANSFORMER (REPORTER for the last mode), with secondary roles off so only that
role's grants count.
"""

from __future__ import annotations

import json
import os
import sys
import warnings

import snowflake.connector

warnings.filterwarnings("ignore", category=FutureWarning)

DEV_NAME = os.environ.get("DBT_DEV_NAME", "TOSIN").upper()
DEV_DB = "CDEBITE_DEV"
GOLD = f"{DEV_DB}.DBT_{DEV_NAME}_GOLD"
SILVER = f"{DEV_DB}.DBT_{DEV_NAME}_SILVER"
BRONZE = "CDEBITE_RAW.BRONZE"
FACTS = [
    "FCT_ORDERS",
    "FCT_ORDER_ITEMS",
    "FCT_PAYMENTS",
    "FCT_APP_EVENTS",
    "FCT_DELIVERIES",
    "FCT_COURIER_SHIFTS",
    "FCT_REFUNDS",
]
PERSONAL = {"FULL_NAME", "EMAIL", "PHONE_NUMBER", "PHONE_DIGITS", "PHONE_EXTENSION"}

failed = False


def ok(name: str, detail: object = "") -> None:
    print(f"  {name:<60} OK    {detail}")


def fail(name: str, detail: object = "") -> None:
    global failed
    failed = True
    print(f"  {name:<60} FAIL  {detail}")


def info(name: str, detail: object = "") -> None:
    print(f"  {name:<60} ..    {detail}")


def connect(role: str):
    conn = snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        authenticator="WORKLOAD_IDENTITY",
        workload_identity_provider="AWS",
        role=role,
        login_timeout=60,
        session_parameters={"QUERY_TAG": json.dumps({"app": "cdebite-check", "check": "dbt"})},
    )
    cur = conn.cursor()
    cur.execute("USE SECONDARY ROLES NONE")
    cur.execute(f"USE WAREHOUSE {os.environ.get('SNOWFLAKE_WAREHOUSE') or 'CDEBITE_WH'}")
    return cur


def one(cur, sql: str):
    return cur.execute(sql).fetchall()[0][0]


def expect_equal(name: str, got, want) -> None:
    if got == want:
        ok(name, f"{got:,}" if isinstance(got, int) else got)
    else:
        fail(name, f"{got} (expected {want})")


def fingerprints(cur) -> dict[str, list]:
    return {
        t: list(cur.execute(f"select count(*), hash_agg(*) from {GOLD}.{t}").fetchall()[0])
        for t in FACTS
    }


def snapshot(path: str) -> None:
    cur = connect("TRANSFORMER")
    print("== Gold row counts match the sources")
    checks = [
        (
            "fct_orders = distinct orders in bronze",
            "FCT_ORDERS",
            f"select count(distinct order_id) from {BRONZE}.SUPABASE__ORDERS",
        ),
        (
            "fct_order_items = distinct items in bronze",
            "FCT_ORDER_ITEMS",
            f"select count(distinct order_item_id) from {BRONZE}.SUPABASE__ORDER_ITEMS",
        ),
        (
            "fct_payments = distinct payments in bronze",
            "FCT_PAYMENTS",
            f"select count(distinct payment_id) from {BRONZE}.SUPABASE__PAYMENTS",
        ),
        (
            "fct_app_events = distinct events in bronze",
            "FCT_APP_EVENTS",
            f"select count(distinct event_id) from {BRONZE}.BOOTCAMP_S3__APP_EVENTS",
        ),
        (
            "fct_deliveries = orders with pings in bronze",
            "FCT_DELIVERIES",
            f"select count(distinct order_id) from {BRONZE}.BOOTCAMP_S3__DRIVER_GPS_PINGS where order_id is not null",
        ),
        (
            "fct_courier_shifts = shifts in the newest sheet copy",
            "FCT_COURIER_SHIFTS",
            f"select count(*) from {SILVER}.INT_COURIER_SHIFTS__CURRENT",
        ),
        (
            "fct_refunds = tickets in the newest sheet copy",
            "FCT_REFUNDS",
            f"select count(*) from {SILVER}.INT_REFUNDS__CURRENT",
        ),
        (
            "dim_users = users + unknown row",
            "DIM_USERS",
            f"select count(distinct user_id) + 1 from {BRONZE}.SUPABASE__USERS",
        ),
        (
            "dim_couriers = couriers + unknown row",
            "DIM_COURIERS",
            f"select count(*) + 1 from {SILVER}.INT_COURIERS__CURRENT",
        ),
        (
            "dim_promotions = promo codes + no-promo row",
            "DIM_PROMOTIONS",
            f"select count(*) + 1 from {SILVER}.INT_PROMOTIONS__CURRENT",
        ),
        (
            "dim_restaurant_contracts = contracts + unknown row",
            "DIM_RESTAURANT_CONTRACTS",
            f"select count(*) + 1 from {SILVER}.INT_RESTAURANT_CONTRACTS__CURRENT",
        ),
    ]
    for name, table, want_sql in checks:
        expect_equal(name, one(cur, f"select count(*) from {GOLD}.{table}"), one(cur, want_sql))
    expect_equal(
        "dim_restaurants: one current version per restaurant",
        one(
            cur,
            f"select count(*) from {GOLD}.DIM_RESTAURANTS where is_current and restaurant_key != '-1'",
        ),
        one(cur, f"select count(distinct restaurant_id) from {BRONZE}.SUPABASE__RESTAURANTS"),
    )
    expect_equal(
        "dim_city: 4 cities + unknown row", one(cur, f"select count(*) from {GOLD}.DIM_CITY"), 5
    )
    expect_equal(
        "dim_date covers 2026 and 2027", one(cur, f"select count(*) from {GOLD}.DIM_DATE"), 730
    )

    print("== Business rules")
    expect_equal(
        "every order finds its contract",
        one(cur, f"select count_if(contract_key = '-1') from {GOLD}.FCT_ORDERS"),
        0,
    )
    expect_equal(
        "delivered and cancelled orders have a margin",
        one(
            cur,
            f"select count_if(is_final and net_contribution_margin is null) from {GOLD}.FCT_ORDERS",
        ),
        0,
    )
    expect_equal(
        "open orders have no margin yet",
        one(
            cur,
            f"select count_if(not is_final and net_contribution_margin is not null) from {GOLD}.FCT_ORDERS",
        ),
        0,
    )
    expect_equal(
        "GPS retries dropped (832 when profiled)",
        one(cur, f"select coalesce(sum(duplicate_pings_dropped), 0) from {GOLD}.FCT_DELIVERIES"),
        832,
    )
    row = cur.execute(
        f"""select count(*), count_if(courier_had_shift), round(sum(net_contribution_margin), 2),
                   round(avg(net_contribution_margin), 2), round(avg(commission_rate), 4)
            from {GOLD}.FCT_ORDERS where order_status = 'delivered'"""
    ).fetchall()[0]
    info("delivered orders matched to a courier shift", f"{row[1]:,} of {row[0]:,}")
    info("net contribution margin, delivered orders (EUR)", f"total {row[2]:,}, per order {row[3]}")
    info("average commission rate", row[4])
    for city, orders, margin in cur.execute(
        f"""select c.city_name, count(*), round(avg(f.net_contribution_margin), 2)
            from {GOLD}.FCT_ORDERS f join {GOLD}.DIM_CITY c on f.city_key = c.city_key
            where f.order_status = 'delivered' group by 1 order by 1"""
    ).fetchall():
        info(f"  {city}", f"{orders:,} delivered, {margin} EUR margin per order")

    print("== Personal data and ownership")
    cols = {
        r[0]
        for r in cur.execute(
            f"select column_name from {DEV_DB}.information_schema.columns where table_schema = 'DBT_{DEV_NAME}_GOLD'"
        ).fetchall()
    }
    leaked = sorted(cols & PERSONAL)
    if leaked:
        fail("no names, emails or phone numbers in gold", leaked)
    else:
        ok("no names, emails or phone numbers in gold", f"{len(cols)} columns checked")
    owners = {
        r[1]
        for r in cur.execute(
            f"select table_name, table_owner from {DEV_DB}.information_schema.tables where table_schema = 'DBT_{DEV_NAME}_GOLD'"
        ).fetchall()
    }
    expect_equal("gold tables owned by TRANSFORMER", owners, {"TRANSFORMER"})

    prints = fingerprints(cur)
    with open(path, "w") as f:
        json.dump(prints, f)
    ok("fingerprinted every fact", ", ".join(f"{t.lower()} {v[0]:,}" for t, v in prints.items()))


def compare(path: str, label: str) -> None:
    cur = connect("TRANSFORMER")
    with open(path) as f:
        before = json.load(f)
    after = fingerprints(cur)
    for table in FACTS:
        if after[table] == before[table]:
            ok(f"{table.lower()} unchanged {label}", f"{after[table][0]:,} rows, same hash")
        else:
            fail(
                f"{table.lower()} unchanged {label}",
                f"before {before[table]}, after {after[table]}",
            )


def reporter() -> None:
    cur = connect("REPORTER")
    try:
        n = one(cur, "select count(*) from CDEBITE_PROD.GOLD.FCT_ORDERS")
        ok("REPORTER reads CDEBITE_PROD.GOLD", f"fct_orders {n:,} rows")
    except snowflake.connector.errors.ProgrammingError as e:
        fail("REPORTER reads CDEBITE_PROD.GOLD", str(e)[:100])
    try:
        cur.execute("select count(*) from CDEBITE_PROD.SILVER.INT_USERS__CURRENT")
        fail("REPORTER refused CDEBITE_PROD.SILVER (personal data)", "query worked")
    except snowflake.connector.errors.ProgrammingError as e:
        ok("REPORTER refused CDEBITE_PROD.SILVER (personal data)", str(e).splitlines()[0][:70])


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "snapshot":
        snapshot(sys.argv[2])
    elif mode == "compare":
        compare(sys.argv[2], sys.argv[3])
    elif mode == "reporter":
        reporter()
    sys.exit(1 if failed else 0)
