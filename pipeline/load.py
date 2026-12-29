"""Load new landing files into bronze.

python -m pipeline.load supabase orders
"""

import json
import os
import sys

import snowflake.connector

STAGE = "@CDEBITE_RAW.LANDING.LANDING_FILES"
FILE_FORMAT = "CDEBITE_RAW.LANDING.PARQUET_FILES"


def connect():
    """Sign in as LOADER with the AWS role, so there's no password."""
    conn = snowflake.connector.connect(
        account=os.environ["SNOWFLAKE_ACCOUNT"],
        user=os.environ["SNOWFLAKE_USER"],
        authenticator="WORKLOAD_IDENTITY",
        workload_identity_provider="AWS",
        role="LOADER",
    )
    conn.cursor().execute("USE SECONDARY ROLES NONE")
    conn.cursor().execute(f"USE WAREHOUSE {os.environ.get('SNOWFLAKE_WAREHOUSE') or 'CDEBITE_WH'}")
    return conn


def load_table(cur, source, table):
    """Create the bronze table on the first run, then copy in the files it hasn't seen yet."""
    bronze = f"CDEBITE_RAW.BRONZE.{source}__{table}".upper()
    folder = f"{STAGE}/{source}/{table}/"

    # Columns and types come from the Parquet files themselves.
    cur.execute(f"""
        CREATE TABLE IF NOT EXISTS {bronze} USING TEMPLATE (
            SELECT ARRAY_AGG(OBJECT_CONSTRUCT(
                'COLUMN_NAME', COLUMN_NAME, 'TYPE', TYPE, 'NULLABLE', TRUE
            )) WITHIN GROUP (ORDER BY ORDER_ID)
            FROM TABLE(INFER_SCHEMA(
                LOCATION => '{folder}', FILE_FORMAT => '{FILE_FORMAT}', IGNORE_CASE => TRUE
            ))
        )
    """)
    cur.execute(f"ALTER TABLE {bronze} SET ENABLE_SCHEMA_EVOLUTION = TRUE")
    cur.execute(f"ALTER TABLE {bronze} ADD COLUMN IF NOT EXISTS _LANDING_FILE VARCHAR")
    cur.execute(f"ALTER TABLE {bronze} ADD COLUMN IF NOT EXISTS _LOADED_AT TIMESTAMP_LTZ")

    # Snowflake remembers which files it loaded. A bad file stops the load and fails the task.
    cur.execute(f"""
        COPY INTO {bronze}
        FROM {folder}
        PATTERN = '.*[.]parquet'
        FILE_FORMAT = (FORMAT_NAME = '{FILE_FORMAT}')
        MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
        INCLUDE_METADATA = (
            _LANDING_FILE = METADATA$FILENAME, _LOADED_AT = METADATA$START_SCAN_TIME
        )
        ON_ERROR = ABORT_STATEMENT
    """)
    files = [row for row in cur.fetchall() if len(row) > 1]  # one short row means nothing new
    return {"files": len(files), "rows": sum(row[3] for row in files)}


if __name__ == "__main__":
    with connect() as conn:
        print(json.dumps(load_table(conn.cursor(), *sys.argv[1:3])))
