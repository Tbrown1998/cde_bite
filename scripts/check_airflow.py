"""Snowflake half of my Airflow checks (check-airflow-dag.sh, check-production-host.sh and
run-failure-drills.sh). Run those scripts, not this file.

  fingerprint <file>       saves count and HASH_AGG of every gold table to <file>
  compare <file>           fingerprints gold again and compares with <file>
  run <run_id> <status>    the run's row in AUDIT.PIPELINE_RUNS has that status, and its
                           files are in AUDIT.FILE_LOADS
  drill <run_id>           the drill run is FAILED in PIPELINE_RUNS with the
                           marketing_campaigns_promos extract as its only failed task
  production <run_id> <image_version>
                           a run on the EC2 host: SUCCESS, built prod with that image,
                           and its files are in AUDIT.FILE_LOADS
  failed-run <run_id> <task> [<task> ...]
                           a failure drill run is FAILED in PIPELINE_RUNS and lists these
                           tasks among its failed tasks (scripts/run-failure-drills.sh)
  stored-failures <test_name>
                           dbt stored that test's failing rows in production's TEST_FAILURES

Signs in as LAPTOP_ADMIN with my AWS session (workload identity, no password) and works
as TRANSFORMER with secondary roles off. Gold is the schema the DAG built: my dev schema
when DBT_TARGET is dev, CDEBITE_PROD.GOLD when it is prod.
"""

from __future__ import annotations

import json
import os
import sys
import warnings

import snowflake.connector

warnings.filterwarnings("ignore", category=FutureWarning)

TARGET = os.environ.get("DBT_TARGET", "dev")
DEV_NAME = os.environ.get("DBT_DEV_NAME", "TOSIN").upper()
GOLD = "CDEBITE_PROD.GOLD" if TARGET == "prod" else f"CDEBITE_DEV.DBT_{DEV_NAME}_GOLD"
RUNS = "CDEBITE_RAW.AUDIT.PIPELINE_RUNS"
FILE_LOADS = "CDEBITE_RAW.AUDIT.FILE_LOADS"

failed = False


DRILL_TASK = "sheets.marketing_campaigns_promos.extract"


def ok(name: str, detail: object = "") -> None:
    print(f"  {name:<60} OK    {detail}")


def fail(name: str, detail: object = "") -> None:
    global failed
    failed = True
    print(f"  {name:<60} FAIL  {detail}")


def connect():
    conn = snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        authenticator="WORKLOAD_IDENTITY",
        workload_identity_provider="AWS",
        role="TRANSFORMER",
        login_timeout=60,
        session_parameters={"QUERY_TAG": json.dumps({"app": "cdebite-check", "check": "airflow"})},
    )
    cur = conn.cursor()
    cur.execute("USE SECONDARY ROLES NONE")
    cur.execute(f"USE WAREHOUSE {os.environ.get('SNOWFLAKE_WAREHOUSE') or 'CDEBITE_WH'}")
    return cur


def gold_tables(cur) -> list[str]:
    db, schema = GOLD.split(".")
    rows = cur.execute(
        f"select table_name from {db}.information_schema.tables "
        "where table_schema = %s and table_type = 'BASE TABLE' order by 1",
        (schema,),
    ).fetchall()
    return [r[0] for r in rows]


def fingerprints(cur) -> dict[str, list]:
    return {
        t: [
            str(v)
            for v in cur.execute(f"select count(*), hash_agg(*) from {GOLD}.{t}").fetchall()[0]
        ]
        for t in gold_tables(cur)
    }


def fingerprint(path: str) -> None:
    prints = fingerprints(connect())
    with open(path, "w") as f:
        json.dump(prints, f, indent=1)
    if len(prints) >= 14:
        ok(f"gold tables fingerprinted ({GOLD})", f"{len(prints)} tables")
    else:
        fail(f"gold tables fingerprinted ({GOLD})", f"{len(prints)} tables, expected 14")


def compare(path: str) -> None:
    with open(path) as f:
        before = json.load(f)
    after = fingerprints(connect())
    changed = [t for t in sorted(set(before) | set(after)) if before.get(t) != after.get(t)]
    if changed:
        for t in changed:
            fail(f"{t} identical after the second run", f"{before.get(t)} -> {after.get(t)}")
    else:
        rows = sum(int(v[0]) for v in after.values())
        ok("every gold table identical after the second run", f"{len(after)} tables, {rows:,} rows")


def run_row(cur, run_id: str) -> dict | None:
    cur.execute(
        f"select status, failed_tasks, rows_extracted, files_loaded, rows_loaded, files_skipped, "
        f"duration_seconds, dbt_target, freshness, image_version from {RUNS} where run_id = %s",
        (run_id,),
    )
    row = cur.fetchone()
    if not row:
        return None
    names = [d[0].lower() for d in cur.description]
    return dict(zip(names, row, strict=True))


def run(run_id: str, want: str) -> None:
    cur = connect()
    row = run_row(cur, run_id)
    if row is None:
        fail("run recorded in AUDIT.PIPELINE_RUNS", f"no row for {run_id}")
        return
    if row["status"] == want:
        ok("run recorded in AUDIT.PIPELINE_RUNS", f"{row['status']} in {row['duration_seconds']} s")
    else:
        fail("run recorded in AUDIT.PIPELINE_RUNS", f"{row['status']} (expected {want})")
    ok(
        "  rows extracted / files loaded / rows loaded / skipped",
        f"{row['rows_extracted']:,} / {row['files_loaded']:,} / {row['rows_loaded']:,} / "
        f"{row['files_skipped']}",
    )
    files = cur.execute(
        f"select count(*), count_if(status = 'LOADED') from {FILE_LOADS} where run_id = %s",
        (run_id,),
    ).fetchone()
    name = "its loaded files are in AUDIT.FILE_LOADS with the same run ID"
    if files[1] == row["files_loaded"]:
        ok(name, f"{files[1]} LOADED of {files[0]} rows")
    else:
        fail(name, f"{files[1]} LOADED rows, run says {row['files_loaded']}")
    fresh = json.loads(row["freshness"]) if row["freshness"] else {}
    if fresh:
        ok("freshness recorded", f"pass {len(fresh.get('pass', []))}, warn {fresh.get('warn')}")


def drill(run_id: str) -> None:
    cur = connect()
    row = run_row(cur, run_id)
    if row is None:
        fail("drill run recorded in AUDIT.PIPELINE_RUNS", f"no row for {run_id}")
        return
    tasks = json.loads(row["failed_tasks"] or "[]")
    if row["status"] == "FAILED" and tasks == [DRILL_TASK]:
        ok("drill run recorded as FAILED with the failed task", ", ".join(tasks))
    else:
        fail("drill run recorded as FAILED with the failed task", f"{row['status']} {tasks}")


def failed_run(run_id: str, *tasks: str) -> None:
    row = run_row(connect(), run_id)
    if row is None:
        fail("drill run recorded in AUDIT.PIPELINE_RUNS", f"no row for {run_id}")
        return
    failed_tasks = json.loads(row["failed_tasks"] or "[]")
    missing = [t for t in tasks if t not in failed_tasks]
    name = "recorded in AUDIT.PIPELINE_RUNS as FAILED with its failed task"
    if row["status"] == "FAILED" and not missing:
        ok(name, ", ".join(failed_tasks))
    else:
        fail(name, f"{row['status']} {failed_tasks}, expected {list(tasks)}")


def stored_failures(test_name: str) -> None:
    table = f"CDEBITE_PROD.TEST_FAILURES.{test_name.upper()}"
    try:
        n = connect().execute(f"select count(*) from {table}").fetchone()[0]
    except snowflake.connector.errors.ProgrammingError as e:
        fail("failing rows stored in Snowflake", f"{table}: {e.msg}")
        return
    if n > 0:
        ok("failing rows stored in Snowflake", f"{n} rows in {table}")
    else:
        fail("failing rows stored in Snowflake", f"{table} is empty")


def production(run_id: str, image_version: str) -> None:
    run(run_id, "SUCCESS")
    row = run_row(connect(), run_id)
    if row is None:
        return
    if row["dbt_target"] == "prod":
        ok("run built production (DBT_TARGET)", row["dbt_target"])
    else:
        fail("run built production (DBT_TARGET)", row["dbt_target"])
    if row["image_version"] == image_version:
        ok("run used the release image (IMAGE_VERSION)", row["image_version"])
    else:
        fail(
            "run used the release image (IMAGE_VERSION)",
            f"{row['image_version']}, expected {image_version}",
        )


def main(argv: list[str]) -> int:
    mode, *args = argv
    modes = {
        "fingerprint": fingerprint,
        "compare": compare,
        "run": run,
        "drill": drill,
        "production": production,
        "failed-run": failed_run,
        "stored-failures": stored_failures,
    }
    modes[mode](*args)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
