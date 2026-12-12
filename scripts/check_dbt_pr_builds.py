"""Snowflake half of scripts/check-dbt-pr-builds.sh. Run that script, not this file.

Signs in as LAPTOP_ADMIN with my AWS session (workload identity, no password), as TERRAFORM
for the user and role checks and as SYSADMIN for the schema and table lookups.

    access          CI_DBT and CI_TRANSFORMER are set up as designed, and CI_TRANSFORMER is
                    refused every write outside CDEBITE_CI (tried for real, as that role)
    schemas <pr>    the PR_<pr>* schemas in CDEBITE_CI and their tables, as JSON
    altered <model> when production's copy of a gold model last changed, as JSON
"""

from __future__ import annotations

import contextlib
import json
import os
import sys
import warnings

import snowflake.connector
from snowflake.connector import DictCursor

warnings.filterwarnings("ignore", category=FutureWarning)

failed = False


def ok(name: str, detail: str = "") -> None:
    print(f"  {name:<58} OK    {detail}")


def fail(name: str, detail: str = "") -> None:
    global failed
    failed = True
    print(f"  {name:<58} FAIL  {detail}")


def rows(cur: DictCursor, sql: str, params: tuple = ()) -> list[dict]:
    cur.execute(sql, params)
    return [{k.lower(): v for k, v in r.items()} for r in cur.fetchall()]


def connect(role: str) -> snowflake.connector.SnowflakeConnection:
    return snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user="LAPTOP_ADMIN",
        authenticator="WORKLOAD_IDENTITY",
        workload_identity_provider="AWS",
        role=role,
        warehouse="CDEBITE_WH",
        login_timeout=60,
    )


def refused(cur: DictCursor, sql: str) -> tuple[bool, str]:
    try:
        cur.execute(sql)
        return False, "allowed"
    except snowflake.connector.errors.ProgrammingError as e:
        return True, str(e.msg).splitlines()[0][:60]


def access(cur: DictCursor) -> None:
    u = rows(cur, "SHOW USERS LIKE 'CI_DBT'")
    if not u:
        fail("Snowflake user CI_DBT", "missing: terraform apply in infra/snowflake")
        return
    u = u[0]
    ok("Snowflake user CI_DBT", f"type {u.get('type')}")
    if str(u.get("default_role")).upper() == "CI_TRANSFORMER":
        ok("CI_DBT default role CI_TRANSFORMER")
    else:
        fail("CI_DBT default role CI_TRANSFORMER", str(u.get("default_role")))
    secrets = (str(u.get("has_password")).lower(), str(u.get("has_rsa_public_key")).lower())
    if secrets == ("false", "false"):
        ok("CI_DBT has no password and no key")
    else:
        fail("CI_DBT has no password and no key", "found one")
    # Snowflake keeps the identity as JSON with the account ID and the role name (no path).
    found = []
    for r in rows(cur, "SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER CI_DBT"):
        for v in r.values():
            with contextlib.suppress(TypeError, ValueError):
                d = json.loads(v)
                if isinstance(d, dict) and "iamRole" in d:
                    found.append((d.get("awsAccount"), d.get("iamRole")))
    if len(found) == 1 and found[0][1] == "cdebite-github-dbt":
        ok("CI_DBT signs in only as AWS role cdebite-github-dbt", f"account {found[0][0]}")
    else:
        fail("CI_DBT signs in only as AWS role cdebite-github-dbt", str(found)[:80])

    grants = rows(cur, "SHOW GRANTS TO ROLE CI_TRANSFORMER")
    writes = sorted(
        f"{g['privilege']} on {g['name']}"
        for g in grants
        if g["privilege"] not in ("USAGE", "SELECT") and not str(g["name"]).startswith("CDEBITE_CI")
    )
    if writes:
        fail("CI_TRANSFORMER: no write privilege outside CDEBITE_CI", ", ".join(writes)[:80])
    else:
        ok("CI_TRANSFORMER: no write privilege outside CDEBITE_CI", f"{len(grants)} grants")
    if any(g["privilege"] == "CREATE SCHEMA" and g["name"] == "CDEBITE_CI" for g in grants):
        ok("CI_TRANSFORMER: CREATE SCHEMA in CDEBITE_CI")
    else:
        fail("CI_TRANSFORMER: CREATE SCHEMA in CDEBITE_CI", "missing")
    t = rows(cur, "SHOW GRANTS TO ROLE TRANSFORMER")
    if any(g["name"] == "CDEBITE_CI" and g["privilege"] == "CREATE SCHEMA" for g in t):
        fail("TRANSFORMER no longer builds in CDEBITE_CI", "still has CREATE SCHEMA")
    else:
        ok("TRANSFORMER no longer builds in CDEBITE_CI")

    # Tried for real, as CI_TRANSFORMER (SYSADMIN inherits it). Every one must be refused.
    # Secondary roles off, or my own admin roles would quietly allow what CI_TRANSFORMER can't.
    cur.execute("USE ROLE CI_TRANSFORMER")
    cur.execute("USE SECONDARY ROLES NONE")
    tries = {
        "create a table in CDEBITE_PROD.GOLD": "CREATE TABLE CDEBITE_PROD.GOLD.CI_PROBE (x INT)",
        "create a table in CDEBITE_PROD.SILVER": (
            "CREATE TABLE CDEBITE_PROD.SILVER.CI_PROBE (x INT)"
        ),
        "create a schema in CDEBITE_DEV": "CREATE SCHEMA CDEBITE_DEV.CI_PROBE",
        "create a table in CDEBITE_RAW.BRONZE": "CREATE TABLE CDEBITE_RAW.BRONZE.CI_PROBE (x INT)",
    }
    for label, sql in tries.items():
        no, why = refused(cur, sql)
        (ok if no else fail)(f"CI_TRANSFORMER can't {label}", why)
        if not no:  # it got through: remove what it made
            drop = sql.split(" (")[0].replace("CREATE TABLE", "DROP TABLE IF EXISTS")
            cur.execute(drop.replace("CREATE SCHEMA", "DROP SCHEMA IF EXISTS"))
    no, why = refused(cur, "SELECT COUNT(*) FROM CDEBITE_PROD.GOLD.DIM_DATE")
    (fail if no else ok)("CI_TRANSFORMER reads production gold (for --defer)", why if no else "")
    cur.execute("USE ROLE TERRAFORM")


def schemas(cur: DictCursor, pr: str) -> None:
    found = rows(
        cur,
        "SELECT table_schema, table_name FROM CDEBITE_CI.INFORMATION_SCHEMA.TABLES "
        "WHERE table_schema = %s OR STARTSWITH(table_schema, %s)",
        (f"PR_{int(pr)}", f"PR_{int(pr)}_"),
    )
    names = rows(
        cur,
        "SELECT schema_name FROM CDEBITE_CI.INFORMATION_SCHEMA.SCHEMATA "
        "WHERE schema_name = %s OR STARTSWITH(schema_name, %s)",
        (f"PR_{int(pr)}", f"PR_{int(pr)}_"),
    )
    print(
        json.dumps(
            {
                "schemas": sorted(r["schema_name"] for r in names),
                "tables": sorted(f"{r['table_schema']}.{r['table_name']}" for r in found),
            }
        )
    )


def altered(cur: DictCursor, model: str) -> None:
    r = rows(
        cur,
        "SELECT last_altered FROM CDEBITE_PROD.INFORMATION_SCHEMA.TABLES "
        "WHERE table_schema = 'GOLD' AND table_name = %s",
        (model.upper(),),
    )
    print(json.dumps({"last_altered": str(r[0]["last_altered"]) if r else None}))


def main() -> int:
    mode = sys.argv[1] if len(sys.argv) > 1 else "access"
    # TERRAFORM owns CI_DBT and the roles, so only it may describe them. SYSADMIN inherits
    # CI_TRANSFORMER and TRANSFORMER, so it sees the PR schemas and production's tables.
    try:
        conn = connect("TERRAFORM" if mode == "access" else "SYSADMIN")
    except Exception as e:  # any sign-in failure ends the check
        fail("LAPTOP_ADMIN signs in", str(e).splitlines()[0][:80])
        return 1
    cur = conn.cursor(DictCursor)
    if mode == "access":
        access(cur)
    elif mode == "schemas":
        schemas(cur, sys.argv[2])
    elif mode == "altered":
        altered(cur, sys.argv[2])
    conn.close()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
