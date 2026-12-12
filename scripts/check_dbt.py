"""Snowflake half of scripts/check-dbt-models.sh. Run that script, not this file.

  snapshot <file>         after a build: checks row counts, contracts, margins, personal
                          data and ownership in my dev gold schema, then saves a
                          fingerprint (HASH_AGG) of every fact table to <file>
  compare <file> <label>  fingerprints the facts again and compares with <file>
  contracts <manifest>    gold in Snowflake matches its contracts: column comments
                          (persist_docs), primary keys and NOT NULL columns
  elementary              Elementary recorded the build's runs and test results
  review                  courier cost by rate source, shift pay charged vs idle, and
                          contract names that differ from Supabase
  drill-break             sets one order's commission_rate to 1.5 in my dev gold and
                          prints its order_id (the drill's broken row)
  drill-verify <order_id> the broken row is in TEST_FAILURES and Elementary saw the fail
  reporter                after a prod build: REPORTER reads gold and is refused silver
  prod-keys               after a prod build: every prod gold table has its primary key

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
ELEMENTARY = f"{DEV_DB}.DBT_{DEV_NAME}_ELEMENTARY"
FAILURES = f"{DEV_DB}.DBT_{DEV_NAME}_TEST_FAILURES"
DRILL_TEST = "fct_orders_commission_rate_is_a_rate"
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


def gold_contracts(manifest_path: str) -> dict[str, dict]:
    """Gold models from the manifest: table name -> {columns, not_null, primary_key}."""
    with open(manifest_path) as f:
        nodes = json.load(f)["nodes"].values()
    out = {}
    for node in nodes:
        if node["resource_type"] != "model" or not node["path"].startswith("gold/"):
            continue
        cols = node["columns"]
        out[node["name"].upper()] = {
            "enforced": node["config"]["contract"]["enforced"],
            "columns": {c.upper() for c in cols},
            "described": {c.upper() for c, v in cols.items() if v.get("description")},
            "not_null": {
                c.upper()
                for c, v in cols.items()
                if any(k["type"] == "not_null" for k in v.get("constraints", []))
            },
        }
    return out


def contracts(manifest_path: str) -> None:
    models = gold_contracts(manifest_path)
    enforced = [t for t, m in models.items() if m["enforced"]]
    expect_equal("gold models with an enforced contract", len(enforced), len(models))
    undocumented = sorted(
        f"{t.lower()}.{c.lower()}" for t, m in models.items() for c in m["columns"] - m["described"]
    )
    if undocumented:
        fail("every gold column has a description", ", ".join(undocumented[:8]))
    else:
        ok(
            "every gold column has a description",
            f"{sum(len(m['columns']) for m in models.values())} columns",
        )

    cur = connect("TRANSFORMER")
    schema = f"DBT_{DEV_NAME}_GOLD"
    rows = cur.execute(
        f"""select table_name, column_name, is_nullable, comment
            from {DEV_DB}.information_schema.columns where table_schema = '{schema}'"""
    ).fetchall()
    no_comment = sorted(f"{t.lower()}.{c.lower()}" for t, c, _, comment in rows if not comment)
    if no_comment:
        fail("column comments in Snowflake (persist_docs)", ", ".join(no_comment[:8]))
    else:
        ok("column comments in Snowflake (persist_docs)", f"{len(rows)} columns")
    table_comments = cur.execute(
        f"""select count_if(comment is null) from {DEV_DB}.information_schema.tables
            where table_schema = '{schema}'"""
    ).fetchall()[0][0]
    expect_equal("tables without a comment", table_comments, 0)

    in_snowflake = {(t, c) for t, c, nullable, _ in rows if nullable == "NO"}
    wanted = {(t, c) for t, m in models.items() for c in m["not_null"]}
    missing = sorted(f"{t.lower()}.{c.lower()}" for t, c in wanted - in_snowflake)
    if missing:
        fail("NOT NULL constraints in Snowflake", ", ".join(missing[:8]))
    else:
        ok("NOT NULL constraints in Snowflake", f"{len(wanted)} columns")

    cur.execute(f"show primary keys in schema {DEV_DB}.{schema}")
    with_pk = {r[3] for r in cur.fetchall()}
    expect_equal(
        "gold tables with a primary key (recorded, not enforced)", len(with_pk), len(models)
    )


def elementary() -> None:
    cur = connect("TRANSFORMER")
    for table, what in [
        ("DBT_INVOCATIONS", "dbt commands recorded"),
        ("DBT_RUN_RESULTS", "model, test and seed results recorded"),
        ("ELEMENTARY_TEST_RESULTS", "test results recorded"),
    ]:
        try:
            n = one(cur, f"select count(*) from {ELEMENTARY}.{table}")
            ok(f"Elementary: {what}", f"{n:,} rows in {table.lower()}")
        except snowflake.connector.errors.ProgrammingError as e:
            fail(f"Elementary: {what}", str(e).splitlines()[0][:80])
    try:
        rows = cur.execute(
            f"""select status, count(*) from {ELEMENTARY}.ELEMENTARY_TEST_RESULTS
                where detected_at > dateadd('hour', -2, current_timestamp())
                group by status order by status"""
        ).fetchall()
        info("Elementary: test results in the last 2 hours", ", ".join(f"{s}={n}" for s, n in rows))
    except snowflake.connector.errors.ProgrammingError:
        pass


def review() -> None:
    """The numbers behind the two warnings, so I can decide what (if anything) to fix."""
    cur = connect("TRANSFORMER")
    print("  -- Courier cost per delivered order, by where the hourly rate came from")
    rows = cur.execute(
        f"""select rate_source, count(*), round(avg(minutes_on_order), 1),
                   round(avg(courier_cost), 2), round(sum(courier_cost), 2)
            from {SILVER}.INT_ORDERS__COURIER_COST
            group by rate_source order by 2 desc"""
    ).fetchall()
    total = sum(r[1] for r in rows)
    for source, n, minutes, avg_cost, sum_cost in rows:
        pct = round(100 * n / total, 1) if total else 0
        info(
            f"  {source}",
            f"{n:,} orders ({pct} %), {minutes} min on order, {avg_cost} EUR each, {sum_cost:,} EUR",
        )
    row = cur.execute(
        f"""select round(sum(total_pay), 2), round(sum(pay_charged_to_orders), 2),
                   round(sum(pay_not_charged_to_orders), 2)
            from {GOLD}.FCT_COURIER_SHIFTS"""
    ).fetchall()[0]
    info("shift pay in the sheet (EUR)", f"{row[0]:,}")
    info("  charged to orders inside their shift", f"{row[1]:,}")
    info("  not charged to any order (idle time)", f"{row[2]:,}")

    print("  -- Contracts whose restaurant name differs from Supabase")
    rows = cur.execute(
        f"""
        with restaurants as (
            select restaurant_id, restaurant_name
            from {SILVER}.INT_RESTAURANTS__VERSIONS where is_current
        )
        select
            c.contract_id,
            c.restaurant_id,
            c.restaurant_name_on_contract,
            r.restaurant_name,
            editdistance(lower(c.restaurant_name_on_contract), lower(r.restaurant_name)) as edits,
            (select listagg(o.restaurant_id, ',') from restaurants o
             where lower(o.restaurant_name) = lower(c.restaurant_name_on_contract)) as name_belongs_to
        from {SILVER}.INT_RESTAURANT_CONTRACTS__CURRENT c
        join restaurants r on c.restaurant_id = r.restaurant_id
        where lower(c.restaurant_name_on_contract) != lower(r.restaurant_name)
        order by edits
        """
    ).fetchall()
    contracts_total = one(cur, f"select count(*) from {SILVER}.INT_RESTAURANT_CONTRACTS__CURRENT")
    info("contracts", f"{contracts_total:,}")
    info("  name differs from Supabase", f"{len(rows):,}")
    info("    small typo (3 edits or fewer)", f"{sum(1 for r in rows if r[4] <= 3):,}")
    info("    name is another restaurant's (wrong ID?)", f"{sum(1 for r in rows if r[5]):,}")
    for r in rows[:10]:
        info(f"    {r[0]}", f"sheet '{r[2]}' vs Supabase '{r[3]}' ({r[4]} edits)")


def drill_break() -> None:
    cur = connect("TRANSFORMER")
    order_id = one(cur, f"select min(order_id) from {GOLD}.FCT_ORDERS")
    cur.execute(f"update {GOLD}.FCT_ORDERS set commission_rate = 1.5 where order_id = '{order_id}'")
    print(order_id)


def drill_verify(order_id: str) -> None:
    cur = connect("TRANSFORMER")
    table = f"{FAILURES}.{DRILL_TEST.upper()}"
    try:
        rows = cur.execute(f"select order_id, commission_rate from {table}").fetchall()
    except snowflake.connector.errors.ProgrammingError as e:
        fail("failing row stored in TEST_FAILURES", str(e).splitlines()[0][:80])
        return
    if [r for r in rows if r[0] == order_id and float(r[1]) == 1.5]:
        ok("failing row stored in TEST_FAILURES", f"{table.lower()}: order {order_id}, rate 1.5")
    else:
        fail(
            "failing row stored in TEST_FAILURES",
            f"{len(rows)} rows, order {order_id} not among them",
        )
    try:
        status = cur.execute(
            f"""select status from {ELEMENTARY}.ELEMENTARY_TEST_RESULTS
                where lower(test_unique_id) like '%{DRILL_TEST}%'
                order by detected_at desc limit 1"""
        ).fetchall()
        got = status[0][0] if status else "no result"
        expect_equal("Elementary recorded the failed test", got, "fail")
    except snowflake.connector.errors.ProgrammingError as e:
        fail("Elementary recorded the failed test", str(e).splitlines()[0][:80])


def prod_keys() -> None:
    cur = connect("TRANSFORMER")
    cur.execute("show primary keys in schema CDEBITE_PROD.GOLD")
    tables = {r[3] for r in cur.fetchall()}
    if len(tables) == 14:
        ok("prod gold tables have their primary keys", "14 tables")
    else:
        fail(
            "prod gold tables have their primary keys",
            f"{len(tables)} of 14; rebuild the facts once: DBT_TARGET=prod uv run dbt build --full-refresh",
        )


if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == "snapshot":
        snapshot(sys.argv[2])
    elif mode == "compare":
        compare(sys.argv[2], sys.argv[3])
    elif mode == "contracts":
        contracts(sys.argv[2])
    elif mode == "elementary":
        elementary()
    elif mode == "review":
        review()
    elif mode == "drill-break":
        drill_break()
    elif mode == "drill-verify":
        drill_verify(sys.argv[2])
    elif mode == "reporter":
        reporter()
    elif mode == "prod-keys":
        prod_keys()
    sys.exit(1 if failed else 0)
