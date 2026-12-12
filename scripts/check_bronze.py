"""Snowflake half of scripts/check-bronze-load.sh. Run that script, not this file.

Signs in as LAPTOP_ADMIN with my AWS session (workload identity, no password), then:
  - checks the Parquet file format and who may use it (role TERRAFORM)
  - loads every registry table into bronze as LOADER, twice: the second run must load 0 files
  - checks every bronze table: owner LOADER, schema evolution on, load columns present,
    readable by TRANSFORMER, every landing file in it with the same row count as the file
  - drops a corrupt file next to a good one in a scratch folder: the good one loads, the
    corrupt one is skipped and recorded in AUDIT.FILE_LOADS
  - lands a file with two extra columns: they show up in bronze with no code change
Scratch files go under _checks/bronze/<time>/ in landing (kept, a few KB); the scratch
bronze tables are dropped at the end.

Settings come from the environment, set by the shell script.
"""

from __future__ import annotations

import io
import json
import os
import sys
import time
import warnings
from datetime import UTC, datetime
from pathlib import Path
from urllib.parse import urlparse

import boto3
import pyarrow as pa
import pyarrow.parquet as pq
import snowflake.connector
from snowflake.connector import DictCursor

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from extract.registry import load_registry  # noqa: E402
from load.bronze import BRONZE, FILE_FORMAT, FILE_LOADS, LOAD_COLUMNS, load_targets  # noqa: E402
from load.connection import connect  # noqa: E402
from load.targets import Target, targets  # noqa: E402

warnings.filterwarnings("ignore", category=FutureWarning)

ACCOUNT = os.environ["SNOWFLAKE_ACCOUNT"]
LANDING = urlparse(os.environ["LANDING_BUCKET_URL"]).netloc
STAMP = datetime.now(UTC).strftime("%Y%m%d%H%M%S")
RUN = f"check__{STAMP}"

failed = False


def ok(name: str, detail: str = "") -> None:
    print(f"  {name:<60} OK    {detail}")


def fail(name: str, detail: str = "") -> None:
    global failed
    failed = True
    print(f"  {name:<60} FAIL  {detail}")


def info(name: str, detail: str = "") -> None:
    print(f"  {name:<60} ..    {detail}")


def check(condition: bool, name: str, good: str = "", bad: str = "") -> None:
    (ok if condition else fail)(name, good if condition else bad)


def rows(cur, sql: str, params=None) -> list[dict]:
    cur.execute(sql, params)
    return [{k.lower(): v for k, v in r.items()} for r in cur.fetchall()]


# ---- S3 side ----------------------------------------------------------------------


def landing_files(s3, prefix: str) -> dict[str, int]:
    """Every Parquet file under a prefix and its row count, from the file footer."""
    out = {}
    for page in s3.get_paginator("list_objects_v2").paginate(Bucket=LANDING, Prefix=prefix):
        for obj in page.get("Contents", []):
            if obj["Key"].endswith(".parquet"):
                body = s3.get_object(Bucket=LANDING, Key=obj["Key"])["Body"].read()
                out[obj["Key"]] = pq.ParquetFile(io.BytesIO(body)).metadata.num_rows
    return out


def put_parquet(s3, key: str, table: pa.Table) -> None:
    buf = io.BytesIO()
    pq.write_table(table, buf)
    s3.put_object(Bucket=LANDING, Key=key, Body=buf.getvalue())


# ---- Checks ------------------------------------------------------------------------


def check_file_format(admin) -> None:
    print("== Parquet file format")
    ff = rows(admin, f"DESC FILE FORMAT {FILE_FORMAT}")
    props = {str(r.get("property")).upper(): str(r.get("property_value")) for r in ff}
    check(props.get("TYPE") == "PARQUET", f"{FILE_FORMAT} is Parquet", "", str(props.get("TYPE")))
    check(props.get("USE_LOGICAL_TYPE", "").lower() == "true", "uses Parquet logical types")
    grants = rows(admin, f"SHOW GRANTS ON FILE FORMAT {FILE_FORMAT}")
    users = sorted({g["grantee_name"] for g in grants if g["privilege"] == "USAGE"})
    check(users == ["LOADER"], "only LOADER may use it", "LOADER", ", ".join(users) or "nobody")


def check_two_runs(cur, load_cur, all_targets: list[Target]) -> None:
    print("== Load every table, twice (as LOADER)")
    who = rows(cur, "SELECT CURRENT_USER() AS u, CURRENT_ROLE() AS r")[0]
    check(
        who["r"] == "LOADER", "session runs as LOADER only", f"{who['u']} as {who['r']}", who["r"]
    )
    start = time.time()
    first = load_targets(load_cur, all_targets, f"{RUN}__1")
    files = sum(len(r.loaded) for r in first)
    loaded_rows = sum(r.rows_loaded for r in first)
    info(
        "run 1 (anything not loaded before)",
        f"{files} files, {loaded_rows} rows, {time.time() - start:.0f}s",
    )
    for r in first:
        if r.skipped:
            fail(
                f"run 1 {r.target.bronze_table}",
                f"{len(r.skipped)} skipped: {r.skipped[0].first_error}",
            )
    second = load_targets(load_cur, all_targets, f"{RUN}__2")
    again = sum(len(r.loaded) for r in second)
    check(
        again == 0, "run 2 loads 0 files (COPY load history)", "0 files", f"{again} files reloaded"
    )


def check_tables(cur, admin, s3, all_targets: list[Target]) -> None:
    print("== Bronze tables match landing, file by file")
    for t in all_targets:
        name = f"{BRONZE}.{t.bronze_table}"
        found = rows(cur, f"SHOW TABLES LIKE '{t.bronze_table}' IN SCHEMA {BRONZE}")
        found = [f for f in found if f["name"] == t.bronze_table]
        if not found:
            fail(f"{t.bronze_table} exists", "no table (no files landed yet?)")
            continue
        tbl = found[0]
        cols = {
            c["column_name"]: c["data_type"] for c in rows(cur, f"SHOW COLUMNS IN TABLE {name}")
        }
        problems = []
        if tbl["owner"] != "LOADER":
            problems.append(f"owner {tbl['owner']}")
        if str(tbl.get("enable_schema_evolution", "")).upper() != "Y":
            problems.append("schema evolution off")
        missing = [c for c in LOAD_COLUMNS if c not in cols]
        if missing:
            problems.append(f"missing {','.join(missing)}")
        if any(c != c.upper() for c in cols):
            problems.append("lower case column names")
        expected = landing_files(s3, t.stage_path)
        counts = {
            r["f"]: r["n"]
            for r in rows(cur, f"SELECT _LANDING_FILE AS f, COUNT(*) AS n FROM {name} GROUP BY 1")
        }
        wrong = [f for f, n in expected.items() if counts.get(f) != n]
        extra = [f for f in counts if f not in expected]
        dupes = rows(
            cur,
            f"SELECT COUNT(*) AS n FROM (SELECT _LANDING_FILE, _LANDING_FILE_ROW FROM {name} "
            "GROUP BY 1, 2 HAVING COUNT(*) > 1)",
        )[0]["n"]
        if wrong:
            problems.append(f"{len(wrong)} file(s) with wrong or no rows, e.g. {wrong[0]}")
        if extra:
            problems.append(f"{len(extra)} file(s) not in landing")
        if dupes:
            problems.append(f"{dupes} duplicated file rows")
        total = sum(expected.values())
        check(
            not problems,
            f"{t.bronze_table}",
            f"{len(expected)} files, {total} rows, {len(cols)} cols",
            "; ".join(problems),
        )
    grants = rows(admin, f"SHOW FUTURE GRANTS IN SCHEMA {BRONZE}")
    readers = {g["grantee_name"] for g in grants if g["privilege"] == "SELECT"}
    check("TRANSFORMER" in readers, "TRANSFORMER reads new bronze tables (future grant)")


def check_bootcamp_types(cur) -> None:
    print("== Bootcamp files (Arrow warned their column types differ between files)")
    for table in ("BOOTCAMP_S3__APP_EVENTS", "BOOTCAMP_S3__DRIVER_GPS_PINGS"):
        try:
            cols = rows(cur, f"SHOW COLUMNS IN TABLE {BRONZE}.{table}")
        except snowflake.connector.errors.ProgrammingError:
            fail(f"{table} columns", "table missing")
            continue
        types = ", ".join(
            f"{c['column_name'].lower()}:{json.loads(c['data_type']).get('type')}"
            for c in cols
            if not c["column_name"].startswith("_")
        )
        info(f"{table} types", types[:200])
    skipped = rows(
        cur,
        f"SELECT COUNT(*) AS n FROM {FILE_LOADS} WHERE SOURCE_NAME = 'bootcamp_s3' "
        "AND STATUS <> 'LOADED' AND RUN_ID LIKE %s",
        (f"{RUN}%",),
    )[0]["n"]
    check(skipped == 0, "every bootcamp file loaded", "0 skipped", f"{skipped} skipped")


def check_quarantine(cur, load_cur, s3) -> None:
    print("== A corrupt file is skipped and recorded (quarantine)")
    folder = f"_checks/bronze/{STAMP}/quarantine/"
    target = Target("_checks", "quarantine", f"CHECK_QUARANTINE_{STAMP}", folder)
    put_parquet(s3, folder + "good_1.parquet", pa.table({"id": [1, 2], "name": ["a", "b"]}))
    load_targets(load_cur, [target], f"{RUN}__q1")  # creates the table from a good file
    s3.put_object(Bucket=LANDING, Key=folder + "corrupt.parquet", Body=b"this is not parquet")
    put_parquet(s3, folder + "good_2.parquet", pa.table({"id": [3], "name": ["c"]}))
    (res,) = load_targets(load_cur, [target], f"{RUN}__q2")
    loaded = [f.file for f in res.loaded]
    skipped = [f.file for f in res.skipped]
    check(
        loaded == [folder + "good_2.parquet"],
        "good file next to it still loads",
        "good_2",
        str(loaded),
    )
    check(
        skipped == [folder + "corrupt.parquet"],
        "corrupt file skipped (SKIP_FILE)",
        "corrupt",
        str(skipped),
    )
    audit = rows(
        cur,
        f"SELECT STATUS AS s, FIRST_ERROR AS e FROM {FILE_LOADS} "
        "WHERE RUN_ID = %s AND FILE_NAME = %s",
        (f"{RUN}__q2", folder + "corrupt.parquet"),
    )
    check(
        len(audit) == 1 and audit[0]["s"] == "LOAD_FAILED",
        "corrupt file in AUDIT.FILE_LOADS as LOAD_FAILED",
        (audit[0]["e"] or "")[:50] if audit else "",
        str(audit),
    )
    n = rows(cur, f"SELECT COUNT(*) AS n FROM {BRONZE}.{target.bronze_table}")[0]["n"]
    check(n == 3, "bronze has only the good rows", "3 rows", f"{n} rows")
    cur.execute(f"DROP TABLE {BRONZE}.{target.bronze_table}")


def check_schema_evolution(cur, load_cur, s3) -> None:
    print("== A new source column shows up in bronze with no code change")
    folder = f"_checks/bronze/{STAMP}/evolve/"
    target = Target("_checks", "evolve", f"CHECK_EVOLVE_{STAMP}", folder)
    table = f"{BRONZE}.{target.bronze_table}"
    put_parquet(s3, folder + "v1.parquet", pa.table({"id": [1], "name": ["a"]}))
    load_targets(load_cur, [target], f"{RUN}__e1")
    before = {c["column_name"] for c in rows(cur, f"SHOW COLUMNS IN TABLE {table}")}
    v2 = pa.table({"id": [2], "name": ["b"], "loyalty_tier": ["gold"], "Signup_Channel": ["app"]})
    put_parquet(s3, folder + "v2.parquet", v2)
    (res,) = load_targets(load_cur, [target], f"{RUN}__e2")
    after = {c["column_name"] for c in rows(cur, f"SHOW COLUMNS IN TABLE {table}")}
    added = sorted(after - before)
    check(
        added == ["LOYALTY_TIER", "SIGNUP_CHANNEL"],
        "new columns added, upper case",
        ", ".join(added),
        ", ".join(added) or "none",
    )
    info("COPY attempts for the new columns", str(res.attempts))
    got = rows(cur, f"SELECT ID AS i, LOYALTY_TIER AS t FROM {table} ORDER BY ID")
    check(
        [(r["i"], r["t"]) for r in got] == [(1, None), (2, "gold")],
        "old rows keep NULL, new row has the value",
        "",
        str(got),
    )
    cur.execute(f"DROP TABLE {table}")


def main() -> int:
    print("== Sign in (workload identity, my AWS session)")
    try:
        admin_conn = snowflake.connector.connect(
            account=ACCOUNT,
            user="LAPTOP_ADMIN",
            authenticator="WORKLOAD_IDENTITY",
            workload_identity_provider="AWS",
            role="TERRAFORM",
            login_timeout=60,
        )
        loader_conn = connect(RUN)
    except Exception as e:  # any sign-in failure ends the check
        fail("LAPTOP_ADMIN signs in", str(e).splitlines()[0][:90])
        return 1
    ok("LAPTOP_ADMIN signs in as TERRAFORM and as LOADER")
    s3 = boto3.client("s3", region_name=os.environ.get("AWS_REGION", "eu-central-1"))
    registry = load_registry()
    all_targets = [t for s in registry.sources for t in targets(registry, s.name)]

    with admin_conn, loader_conn:
        check_file_format(admin_conn.cursor(DictCursor))
        admin = admin_conn.cursor(DictCursor)
        cur = loader_conn.cursor(DictCursor)  # for my own queries
        load_cur = loader_conn.cursor()  # the loader reads plain tuples
        check_two_runs(cur, load_cur, all_targets)
        check_tables(cur, admin, s3, all_targets)
        check_bootcamp_types(cur)
        check_quarantine(cur, load_cur, s3)
        check_schema_evolution(cur, load_cur, s3)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
