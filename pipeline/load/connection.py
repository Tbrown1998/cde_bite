"""Signing in to Snowflake as LOADER, with no password or key.

The connector signs a request with my current AWS credentials (workload identity
federation) and Snowflake maps the AWS role to a Snowflake user:
  - on the Airflow host, the cdebite-airflow-host role is the AIRFLOW_HOST user
  - on my laptop, my SSO admin role is the LAPTOP_ADMIN user
Either way the session runs as the LOADER role and nothing else.

Settings come from the environment (my .env on the laptop):
  SNOWFLAKE_ACCOUNT    ZKFALNQ-WD90724
  SNOWFLAKE_USER       AIRFLOW_HOST or LAPTOP_ADMIN
  SNOWFLAKE_WAREHOUSE  optional, CDEBITE_WH when unset or blank
"""

from __future__ import annotations

import json
import os
import re
import warnings
from typing import Any

ROLE = "LOADER"


def connect(run_id: str) -> Any:
    import snowflake.connector

    # The connector warns about future default changes on every run; they don't affect loads.
    warnings.filterwarnings("ignore", category=FutureWarning)
    missing = [k for k in ("SNOWFLAKE_ACCOUNT", "SNOWFLAKE_USER") if not os.environ.get(k)]
    if missing:
        raise RuntimeError(f"set {', '.join(missing)} (see .env.example)")
    conn = snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        authenticator="WORKLOAD_IDENTITY",
        workload_identity_provider="AWS",
        role=ROLE,
        login_timeout=60,
        session_parameters={
            # Every query in Snowflake's history says which run sent it.
            "QUERY_TAG": json.dumps({"app": "cdebite-load", "run_id": run_id}),
        },
    )
    # LAPTOP_ADMIN also holds SYSADMIN. Secondary roles off means every statement runs
    # with LOADER's grants only, so a missing grant fails here too, not just on the host.
    #
    # The warehouse is set with USE WAREHOUSE, not at connect time: a connect-time
    # warehouse that is blank or not usable is dropped without an error, and the first
    # statement that needs compute fails with "No active warehouse selected".
    warehouse = os.environ.get("SNOWFLAKE_WAREHOUSE") or "CDEBITE_WH"
    with conn.cursor() as cur:
        cur.execute("USE SECONDARY ROLES NONE")
        cur.execute(f"USE WAREHOUSE {_ident(warehouse)}")
    return conn


def _ident(name: str) -> str:
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_$]*", name):
        raise RuntimeError(f"SNOWFLAKE_WAREHOUSE is not a plain name: {name!r}")
    return name
