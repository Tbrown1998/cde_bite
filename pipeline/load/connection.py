"""Snowflake connection as LOADER via workload identity (no password or key).

Env: SNOWFLAKE_ACCOUNT, SNOWFLAKE_USER, optional SNOWFLAKE_WAREHOUSE.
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
            "QUERY_TAG": json.dumps({"app": "cdebite-load", "run_id": run_id}),
        },
    )
    # Secondary roles off so LAPTOP_ADMIN's SYSADMIN can't hide a missing LOADER grant.
    # USE WAREHOUSE instead of a connect param: a bad connect-time warehouse is dropped silently.
    warehouse = os.environ.get("SNOWFLAKE_WAREHOUSE") or "CDEBITE_WH"
    with conn.cursor() as cur:
        cur.execute("USE SECONDARY ROLES NONE")
        cur.execute(f"USE WAREHOUSE {_ident(warehouse)}")
    return conn


def _ident(name: str) -> str:
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_$]*", name):
        raise RuntimeError(f"SNOWFLAKE_WAREHOUSE is not a plain name: {name!r}")
    return name
