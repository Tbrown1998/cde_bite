"""Snowflake half of scripts/check-snowflake.sh. Run that script, not this file.

Signs in as LAPTOP_ADMIN with my AWS session (workload identity federation, no password)
and checks every object in infra/snowflake against its design: warehouse, credit monitor,
databases, managed access schemas, role grants, the Airflow service user and its network
policy, the storage integration and, once the landing trust is in place, the stage.

It also proves the IP allowlist: it gives AIRFLOW_HOST a one-day token restricted to LOADER,
tries to sign in with it from this laptop (expected: refused, wrong IP), then deletes the token.

Expected values come from the environment, set by the shell script from Terraform outputs.
"""

from __future__ import annotations

import contextlib
import json
import os
import sys
import warnings

import snowflake.connector
from snowflake.connector import DictCursor

# The connector warns about future default changes on every run; they don't affect these checks.
warnings.filterwarnings("ignore", category=FutureWarning)

ACCOUNT = os.environ["SNOWFLAKE_ACCOUNT"]
EGRESS_IP = os.environ["EXPECT_EGRESS_IP"]
LANDING_BUCKET = os.environ["EXPECT_LANDING_BUCKET"]
LANDING_ROLE_ARN = os.environ["EXPECT_LANDING_ROLE_ARN"]
EXTERNAL_ID = os.environ["EXPECT_EXTERNAL_ID"]
AIRFLOW_ROLE_ARN = os.environ["EXPECT_AIRFLOW_ROLE_ARN"]
STAGE_EXPECTED = os.environ.get("EXPECT_STAGE", "0") == "1"

STAGE = "CDEBITE_RAW.LANDING.LANDING_FILES"
CHECK_PREFIX = "_checks/"
TOKEN_NAME = "CHECK_FROM_LAPTOP"  # noqa: S105 (a name, not a secret)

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
    if condition:
        ok(name, good)
    else:
        fail(name, bad)


def rows(cur: DictCursor, sql: str) -> list[dict]:
    cur.execute(sql)
    return [{k.lower(): v for k, v in r.items()} for r in cur.fetchall()]


def props(cur: DictCursor, sql: str) -> dict[str, str]:
    """DESC output as {PROPERTY: value}, whatever the column names are called."""
    out = {}
    for r in rows(cur, sql):
        key = r.get("property") or r.get("name")
        value = r.get("property_value", r.get("value"))
        if key is not None:
            out[str(key).upper()] = "" if value is None else str(value)
    return out


def refused(cur: DictCursor, sql: str) -> tuple[bool, str]:
    try:
        cur.execute(sql)
        return False, "allowed"
    except snowflake.connector.errors.ProgrammingError as e:
        return True, str(e.msg).splitlines()[0][:70]


def main() -> int:
    print("== Snowflake sign-in (workload identity, my AWS session)")
    try:
        conn = snowflake.connector.connect(
            account=ACCOUNT,
            user="LAPTOP_ADMIN",
            authenticator="WORKLOAD_IDENTITY",
            workload_identity_provider="AWS",
            role="TERRAFORM",
            login_timeout=60,
        )
    except Exception as e:  # any sign-in failure ends the check
        fail("LAPTOP_ADMIN signs in", str(e).splitlines()[0][:90])
        print("  Is the bootstrap SQL applied, and am I signed in to AWS as my admin role?")
        return 1
    cur = conn.cursor(DictCursor)
    who = rows(cur, "SELECT CURRENT_USER() AS u, CURRENT_ROLE() AS r, CURRENT_REGION() AS g")[0]
    ok("LAPTOP_ADMIN signs in with no password", f"{who['u']} as {who['r']}, {who['g']}")
    check(who["g"].endswith("EU_CENTRAL_1"), "account is in Frankfurt", who["g"], who["g"])

    print("== Warehouse and credit limit")
    wh = rows(cur, "SHOW WAREHOUSES LIKE 'CDEBITE_WH'")
    if wh:
        w = wh[0]
        check(w["size"] == "X-Small", "CDEBITE_WH is X-Small", w["size"], w["size"])
        check(
            int(w["auto_suspend"]) == 60,
            "suspends after 60 idle seconds",
            "",
            str(w["auto_suspend"]),
        )
        check(str(w["auto_resume"]).lower() == "true", "resumes on demand")
        info("CDEBITE_WH state", w["state"])
    else:
        fail("CDEBITE_WH exists", "is infra/snowflake applied?")
    rm = rows(cur, "SHOW RESOURCE MONITORS LIKE 'CDEBITE_MONTHLY'")
    if rm:
        m = rm[0]
        check(
            m.get("level") == "ACCOUNT",
            "CDEBITE_MONTHLY covers the whole account",
            "",
            str(m.get("level")),
        )
        check(m.get("frequency") == "MONTHLY", "monitor resets monthly")
        check(
            str(m.get("suspend_at")).rstrip("%") == "90"
            and str(m.get("suspend_immediately_at")).rstrip("%") == "100",
            "suspends at 90%, immediately at 100%",
            "",
            f"{m.get('suspend_at')} / {m.get('suspend_immediately_at')}",
        )
        info(
            "credits used this month",
            f"{float(m['used_credits']):.2f} of {float(m['credit_quota']):.0f}",
        )
    else:
        fail("CDEBITE_MONTHLY resource monitor", "run the bootstrap SQL")

    print("== Databases and schemas")
    dbs = {r["name"]: r for r in rows(cur, "SHOW DATABASES LIKE 'CDEBITE_%'")}
    for name, transient in {
        "CDEBITE_RAW": False,
        "CDEBITE_PROD": False,
        "CDEBITE_DEV": True,
        "CDEBITE_CI": True,
        "CDEBITE_ADMIN": False,
    }.items():
        if name not in dbs:
            fail(name, "missing")
            continue
        is_transient = "TRANSIENT" in str(dbs[name].get("options", "")).upper()
        kind = "transient" if transient else "permanent"
        check(
            is_transient == transient,
            f"{name} ({kind})",
            f"retention {dbs[name]['retention_time']}d",
        )
    extra = sorted(
        set(dbs) - {"CDEBITE_RAW", "CDEBITE_PROD", "CDEBITE_DEV", "CDEBITE_CI", "CDEBITE_ADMIN"}
    )
    check(not extra, "no other CDEBITE_ databases", "", ", ".join(extra))

    expected_schemas = {
        "CDEBITE_RAW": {"LANDING", "BRONZE", "AUDIT"},
        "CDEBITE_PROD": {"SILVER", "GOLD"},
        "CDEBITE_ADMIN": {"NETWORK"},
    }
    for db, wanted in expected_schemas.items():
        if db not in dbs:
            continue
        found = {r["name"]: r for r in rows(cur, f"SHOW SCHEMAS IN DATABASE {db}")}  # noqa: S608
        check("PUBLIC" not in found, f"{db}: no PUBLIC schema")
        for s in sorted(wanted):
            if s not in found:
                fail(f"{db}.{s}", "missing")
                continue
            managed = "MANAGED ACCESS" in str(found[s].get("options", "")).upper()
            check(managed, f"{db}.{s} is managed access", "", "not managed access")

    print("== Roles and grants")
    grants: dict[str, set[tuple[str, str, str]]] = {}
    for role in ("LOADER", "TRANSFORMER", "REPORTER"):
        g = rows(cur, f"SHOW GRANTS TO ROLE {role}")  # noqa: S608
        grants[role] = {(r["privilege"], r["granted_on"], r["name"].replace('"', "")) for r in g}
        holders = {
            (r["granted_to"], r["grantee_name"]) for r in rows(cur, f"SHOW GRANTS OF ROLE {role}")
        }  # noqa: S608
        check(("ROLE", "SYSADMIN") in holders, f"{role} rolls up to SYSADMIN")

    def has(role: str, privilege: str, on: str, name: str) -> bool:
        return (privilege, on, name) in grants[role]

    def touches(role: str, prefix: str) -> list[str]:
        return sorted(f"{p} {n}" for p, _, n in grants[role] if n.startswith(prefix))

    for role in ("LOADER", "TRANSFORMER", "REPORTER"):
        check(has(role, "USAGE", "WAREHOUSE", "CDEBITE_WH"), f"{role} can use CDEBITE_WH")
    check(
        has("LOADER", "CREATE TABLE", "SCHEMA", "CDEBITE_RAW.BRONZE"),
        "LOADER creates tables in RAW.BRONZE",
    )
    check(
        has("LOADER", "CREATE TABLE", "SCHEMA", "CDEBITE_RAW.AUDIT"),
        "LOADER creates tables in RAW.AUDIT",
    )
    check(
        not touches("LOADER", "CDEBITE_PROD"),
        "LOADER has nothing in PROD",
        "",
        ", ".join(touches("LOADER", "CDEBITE_PROD")),
    )
    for s in ("SILVER", "GOLD"):
        check(
            has("TRANSFORMER", "CREATE TABLE", "SCHEMA", f"CDEBITE_PROD.{s}"),
            f"TRANSFORMER builds in PROD.{s}",
        )
    for db in ("CDEBITE_DEV", "CDEBITE_CI", "CDEBITE_PROD"):
        check(
            has("TRANSFORMER", "CREATE SCHEMA", "DATABASE", db),
            f"TRANSFORMER creates schemas in {db}",
        )
    check(
        not has("TRANSFORMER", "CREATE TABLE", "SCHEMA", "CDEBITE_RAW.BRONZE"),
        "TRANSFORMER can't write bronze",
    )
    check(has("REPORTER", "USAGE", "SCHEMA", "CDEBITE_PROD.GOLD"), "REPORTER sees PROD.GOLD")
    check(
        not has("REPORTER", "USAGE", "SCHEMA", "CDEBITE_PROD.SILVER"),
        "REPORTER can't see PROD.SILVER",
    )
    check(
        not has("REPORTER", "USAGE", "SCHEMA", "CDEBITE_RAW.BRONZE"),
        "REPORTER can't see RAW.BRONZE",
    )
    writes = sorted(
        f"{p} {n}"
        for p, _, n in grants["REPORTER"]
        if p.startswith(("CREATE", "INSERT", "UPDATE", "DELETE", "OWNERSHIP"))
    )
    check(not writes, "REPORTER can't create or write anything", "", ", ".join(writes))

    future = rows(cur, "SHOW FUTURE GRANTS IN SCHEMA CDEBITE_PROD.GOLD")
    fut = {(r["privilege"], r["grant_on"], r["grantee_name"]) for r in future}
    check(
        {("SELECT", "TABLE", "REPORTER"), ("SELECT", "VIEW", "REPORTER")} <= fut,
        "REPORTER reads every future table and view in GOLD",
    )
    future = rows(cur, "SHOW FUTURE GRANTS IN SCHEMA CDEBITE_RAW.BRONZE")
    fut = {(r["privilege"], r["grant_on"], r["grantee_name"]) for r in future}
    check(("SELECT", "TABLE", "TRANSFORMER") in fut, "TRANSFORMER reads every future bronze table")

    print("== Airflow service user")
    u = rows(cur, "SHOW USERS LIKE 'AIRFLOW_HOST'")
    if not u:
        fail("AIRFLOW_HOST exists")
    else:
        u = u[0]
        check(
            str(u.get("type")).upper() == "SERVICE",
            "AIRFLOW_HOST is a SERVICE user",
            "",
            str(u.get("type")),
        )
        check(str(u.get("has_password")).lower() == "false", "AIRFLOW_HOST has no password")
        check(
            u.get("default_role") == "TRANSFORMER",
            "default role TRANSFORMER",
            "",
            str(u.get("default_role")),
        )
        holders = {r["role"] for r in rows(cur, "SHOW GRANTS TO USER AIRFLOW_HOST")}
        check(
            holders == {"LOADER", "TRANSFORMER"},
            "holds exactly LOADER and TRANSFORMER",
            "",
            ", ".join(sorted(holders)),
        )
        try:
            wif = rows(
                cur, "SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER AIRFLOW_HOST"
            )
            # Snowflake keeps the identity as JSON with the account id and the role name
            # (no path), so I compare those fields instead of the full ARN.
            account_id = AIRFLOW_ROLE_ARN.split(":")[4]
            role_name = AIRFLOW_ROLE_ARN.rsplit("/", 1)[-1]
            found = []
            for r in wif:
                for v in r.values():
                    with contextlib.suppress(TypeError, ValueError):
                        d = json.loads(v)
                        if isinstance(d, dict) and "iamRole" in d:
                            found.append((d.get("awsAccount"), d.get("iamRole")))
            matched = found == [(account_id, role_name)]
            text = " ".join(str(v) for r in wif for v in r.values())
            check(
                matched,
                "signs in only as the cdebite-airflow-host role",
                "",
                f"{account_id} {role_name}" if matched else text,
            )
        except snowflake.connector.errors.ProgrammingError as e:
            info("workload identity details", str(e.msg)[:60])
        pol = rows(cur, "SHOW PARAMETERS LIKE 'NETWORK_POLICY' FOR USER AIRFLOW_HOST")
        value = pol[0]["value"] if pol else ""
        check(
            value == "AIRFLOW_HOST_ONLY",
            "network policy AIRFLOW_HOST_ONLY attached",
            "",
            value or "none",
        )

    print("== Network policy")
    p = props(cur, "DESC NETWORK POLICY AIRFLOW_HOST_ONLY")
    allowed = p.get("ALLOWED_NETWORK_RULE_LIST", "")
    check(
        "AIRFLOW_EGRESS_IP" in allowed,
        "AIRFLOW_HOST_ONLY allows only AIRFLOW_EGRESS_IP",
        "",
        allowed[:60],
    )
    check(
        not p.get("ALLOWED_IP_LIST"),
        "no loose IP list on the policy",
        "",
        p.get("ALLOWED_IP_LIST", ""),
    )
    rule = rows(cur, "DESC NETWORK RULE CDEBITE_ADMIN.NETWORK.AIRFLOW_EGRESS_IP")
    values = str(rule[0].get("value_list", "")) if rule else ""
    check(
        values.strip("[]\"' ") == EGRESS_IP,
        "rule = my NAT gateway's Elastic IP",
        values,
        f"{values} vs {EGRESS_IP}",
    )

    print("== Storage integration")
    i = props(cur, "DESC INTEGRATION CDEBITE_LANDING_S3")
    check(i.get("ENABLED", "").lower() == "true", "CDEBITE_LANDING_S3 enabled")
    check(
        i.get("STORAGE_AWS_ROLE_ARN") == LANDING_ROLE_ARN,
        "uses role cdebite-snowflake-landing",
        "",
        i.get("STORAGE_AWS_ROLE_ARN", ""),
    )
    check(i.get("STORAGE_AWS_EXTERNAL_ID") == EXTERNAL_ID, "uses my external ID from infra/iam")
    check(
        i.get("STORAGE_ALLOWED_LOCATIONS", "").strip("[]\"' ") == f"s3://{LANDING_BUCKET}/",
        "allowed location: the landing bucket only",
        "",
        i.get("STORAGE_ALLOWED_LOCATIONS", ""),
    )
    info("Snowflake's AWS user for my account", i.get("STORAGE_AWS_IAM_USER_ARN", "?"))

    print("== Landing stage")
    stages = rows(cur, "SHOW STAGES IN SCHEMA CDEBITE_RAW.LANDING")
    if not stages:
        if STAGE_EXPECTED:
            fail(STAGE, "missing: is the landing trust merged and applied?")
        else:
            info(STAGE, "comes with the landing trust change")
    else:
        cur.execute("USE ROLE LOADER")
        try:
            files = rows(cur, f"LIST @{STAGE}/{CHECK_PREFIX}")  # noqa: S608
            check(
                len(files) > 0,
                "LOADER lists landing through the stage",
                f"{len(files)} file(s) under {CHECK_PREFIX}",
                "no files listed",
            )
        except snowflake.connector.errors.ProgrammingError as e:
            fail("LOADER lists landing through the stage", str(e.msg).splitlines()[0][:70])
        for role in ("TRANSFORMER", "REPORTER"):
            cur.execute(f"USE ROLE {role}")  # noqa: S608
            denied, why = refused(cur, f"LIST @{STAGE}/{CHECK_PREFIX}")  # noqa: S608
            check(denied, f"{role} can't read the stage", why, why)
        cur.execute("USE ROLE TERRAFORM")

    print("== IP allowlist (a login from this laptop as AIRFLOW_HOST)")
    cur.execute("USE ROLE TERRAFORM")
    # Remove a token left over from an earlier run, if any.
    with contextlib.suppress(snowflake.connector.errors.ProgrammingError):
        cur.execute(f"ALTER USER AIRFLOW_HOST REMOVE PROGRAMMATIC ACCESS TOKEN {TOKEN_NAME}")  # noqa: S608
    try:
        t = rows(
            cur,
            f"ALTER USER AIRFLOW_HOST ADD PROGRAMMATIC ACCESS TOKEN {TOKEN_NAME} "  # noqa: S608
            "DAYS_TO_EXPIRY = 1 ROLE_RESTRICTION = 'LOADER' "
            "COMMENT = 'Allowlist check from my laptop; removed by the check script'",
        )
        secret = t[0]["token_secret"]
        ok("one-day test token for AIRFLOW_HOST", "role LOADER only")
        try:
            probe = snowflake.connector.connect(
                account=ACCOUNT,
                user="AIRFLOW_HOST",
                authenticator="PROGRAMMATIC_ACCESS_TOKEN",
                token=secret,
                login_timeout=30,
            )
            probe.close()
            fail("login from my laptop's IP is refused", "it was ALLOWED: check the network policy")
        except snowflake.connector.errors.DatabaseError as e:
            msg = str(e).splitlines()[0]
            blocked = getattr(e, "errno", None) == 390422 or "IP" in msg
            check(blocked, "login from my laptop's IP is refused", msg[:70], msg[:70])
    except snowflake.connector.errors.ProgrammingError as e:
        fail("one-day test token for AIRFLOW_HOST", str(e.msg).splitlines()[0][:70])
    finally:
        try:
            cur.execute(f"ALTER USER AIRFLOW_HOST REMOVE PROGRAMMATIC ACCESS TOKEN {TOKEN_NAME}")  # noqa: S608
            ok("test token removed")
        except snowflake.connector.errors.ProgrammingError as e:
            info("test token removed", str(e.msg)[:60])

    conn.close()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
