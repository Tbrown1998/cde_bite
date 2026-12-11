"""Connections and helpers for profiling my three source systems from my laptop.

Secrets come from SSM Parameter Store into memory only. Nothing here writes a
credential to disk, and every helper returns aggregates, never customer rows.
"""

from __future__ import annotations

import json
import os
import re
from functools import cache
from pathlib import Path

import boto3
import duckdb
import gspread
import pandas as pd

REGION = "eu-central-1"
SSM_PREFIX = os.environ.get("SSM_PREFIX", "/cdebite/shared")
BOOTCAMP_BUCKET = "cde-capstone-project"
BOOTCAMP_PREFIX = "cdebite/"
REPO_ROOT = Path(__file__).resolve().parents[2]

# The 12 entities in the brief. Supabase names are matched case-insensitively,
# because the brief writes them as Users, Order_Items and so on.
SUPABASE_TABLES = ["users", "restaurants", "orders", "order_items", "payments", "couriers"]
S3_STREAMS = ["app_events", "driver_gps_pings"]


# ---------- secrets ----------


@cache
def secret(name: str) -> str:
    """Read one SecureString from SSM, decrypted, held in memory only."""
    ssm = boto3.client("ssm", region_name=REGION)
    resp = ssm.get_parameter(Name=f"{SSM_PREFIX}/{name}", WithDecryption=True)
    return resp["Parameter"]["Value"]


def sheet_ids() -> list[str]:
    """The 4 sheet IDs live in my git-ignored .env, not in this public repo."""
    env = REPO_ROOT / ".env"
    text = env.read_text() if env.exists() else ""
    match = re.search(r'^GOOGLE_SHEET_IDS="?([^"\n]*)"?$', text, re.MULTILINE)
    ids = (match.group(1) if match else os.environ.get("GOOGLE_SHEET_IDS", "")).split()
    if not ids:
        raise RuntimeError("GOOGLE_SHEET_IDS is empty in .env")
    return ids


# ---------- DuckDB ----------


def connect() -> duckdb.DuckDBPyConnection:
    """An in-memory DuckDB with Supabase attached read-only and the bootcamp bucket readable."""
    con = duckdb.connect()
    con.sql("SET threads = 4; SET memory_limit = '4GB'; SET TimeZone = 'UTC';")
    # ts(x) parses a timestamp whatever its stored type; text that won't parse becomes NULL.
    con.sql("CREATE OR REPLACE MACRO ts(x) AS TRY_CAST(x AS TIMESTAMP)")
    attach_supabase(con)
    attach_bootcamp_s3(con)
    return con


def attach_supabase(con: duckdb.DuckDBPyConnection) -> None:
    """Attach Supabase as the read-only catalog `supa` through the session pooler."""
    creds = json.loads(secret("supabase/credentials"))
    con.sql("INSTALL postgres; LOAD postgres;")
    # A temporary secret lives in this process only and is never persisted.
    host, db, user, pw = (
        _sql_str(creds[k]) for k in ("host", "database_name", "username", "password")
    )
    con.execute(
        f"""
        CREATE OR REPLACE TEMPORARY SECRET supabase (
            TYPE postgres, HOST {host}, PORT 5432, DATABASE {db}, USER {user}, PASSWORD {pw}
        )
        """
    )
    con.sql("ATTACH '' AS supa (TYPE postgres, SECRET supabase, READ_ONLY)")


def attach_bootcamp_s3(con: duckdb.DuckDBPyConnection) -> None:
    """Let DuckDB read s3://cde-capstone-project with the bootcamp key from SSM."""
    con.sql("INSTALL httpfs; LOAD httpfs;")
    con.execute(
        f"""
        CREATE OR REPLACE TEMPORARY SECRET bootcamp (
            TYPE s3,
            KEY_ID {_sql_str(secret("bootcamp/aws_access_key_id"))},
            SECRET {_sql_str(secret("bootcamp/aws_secret_access_key"))},
            REGION '{REGION}',
            SCOPE 's3://{BOOTCAMP_BUCKET}'
        )
        """
    )


def _sql_str(value: str) -> str:
    return "'" + str(value).replace("'", "''") + "'"


def supabase_tables(con: duckdb.DuckDBPyConnection) -> dict[str, str]:
    """Map each entity to its real, quoted Supabase name, e.g. users -> supa."public"."Users"."""
    found = con.sql(
        """
        SELECT table_schema, table_name
        FROM postgres_query('supa', $$
            SELECT table_schema, table_name FROM information_schema.tables
            WHERE table_type = 'BASE TABLE'
              AND table_schema NOT IN ('pg_catalog', 'information_schema')
        $$)
        ORDER BY (table_schema = 'public') DESC
        """
    ).fetchall()
    mapping: dict[str, str] = {}
    for schema, table in found:
        key = table.lower()
        if key in SUPABASE_TABLES and key not in mapping:
            mapping[key] = f'supa."{schema}"."{table}"'
    missing = set(SUPABASE_TABLES) - set(mapping)
    if missing:
        raise RuntimeError(f"not found in Supabase: {sorted(missing)}")
    return mapping


# ---------- S3 listing ----------


def list_s3(stream: str) -> pd.DataFrame:
    """Every object under one bootcamp stream: key, size in MB and last modified time."""
    s3 = boto3.client(
        "s3",
        region_name=REGION,
        aws_access_key_id=secret("bootcamp/aws_access_key_id"),
        aws_secret_access_key=secret("bootcamp/aws_secret_access_key"),
    )
    rows = []
    for page in s3.get_paginator("list_objects_v2").paginate(
        Bucket=BOOTCAMP_BUCKET, Prefix=f"{BOOTCAMP_PREFIX}{stream}/"
    ):
        for obj in page.get("Contents", []):
            rows.append(
                {
                    "key": obj["Key"],
                    "size_mb": obj["Size"] / 1_048_576,
                    "last_modified": obj["LastModified"],
                }
            )
    return pd.DataFrame(rows)


def s3_glob(stream: str) -> str:
    return f"s3://{BOOTCAMP_BUCKET}/{BOOTCAMP_PREFIX}{stream}/**/*.parquet"


# ---------- Google Sheets ----------


def load_sheets() -> dict[str, pd.DataFrame]:
    """Every worksheet of the 4 sheets as raw strings, headers exactly as typed."""
    key = json.loads(secret("google/sheets_sa_key"))
    gc = gspread.service_account_from_dict(key, scopes=gspread.auth.READONLY_SCOPES)
    frames: dict[str, pd.DataFrame] = {}
    for sid in sheet_ids():
        book = gc.open_by_key(sid)
        for ws in book.worksheets():
            values = ws.get_all_values()
            name = book.title if len(book.worksheets()) == 1 else f"{book.title}/{ws.title}"
            if not values:
                frames[name] = pd.DataFrame()
                continue
            frames[name] = pd.DataFrame(values[1:], columns=_unique(values[0]), dtype="string")
    return frames


def _unique(headers: list[str]) -> list[str]:
    seen: dict[str, int] = {}
    out = []
    for h in headers:
        seen[h] = seen.get(h, 0) + 1
        out.append(h if seen[h] == 1 else f"{h}__dup{seen[h]}")
    return out


def snake(name: str) -> str:
    """How I'd clean a header: trimmed, lower case, non-alphanumerics to single underscores."""
    return re.sub(r"[^0-9a-z]+", "_", name.strip().lower()).strip("_")


# ---------- PII-safe profiling ----------

TEXT_TYPES = ("VARCHAR", "STRING", "TEXT", "JSON")


def summarize(con: duckdb.DuckDBPyConnection, relation: str) -> pd.DataFrame:
    """DuckDB SUMMARIZE, with min and max blanked for text columns so no names,
    emails or phone numbers end up in a notebook."""
    df = con.sql(f"SUMMARIZE {relation}").df()
    text = df["column_type"].str.upper().str.startswith(TEXT_TYPES)
    df.loc[text, ["min", "max"]] = "(text, hidden)"
    keep = ["column_name", "column_type", "count", "null_percentage", "approx_unique", "min", "max"]
    return df[keep]


def shape_pattern(value: str | None) -> str | None:
    """Turn a value into its shape: digits to 9, letters to a. '2026-12-01' -> '9999-99-99'.
    Shows date formats and casing noise without showing the value."""
    if value is None or pd.isna(value):
        return None
    shape = re.sub(r"[0-9]", "9", str(value))
    shape = re.sub(r"[a-z]", "a", shape)
    shape = re.sub(r"[A-Z]", "A", shape)
    return re.sub(r"(a{4,}|A{4,})", lambda m: m.group(0)[:3] + "+", shape)


def patterns(series: pd.Series, top: int = 8) -> pd.DataFrame:
    """Most common shapes in a column, with counts and share."""
    shapes = series.map(shape_pattern)
    counts = shapes.value_counts(dropna=False).head(top)
    pct = (counts.values / len(series) * 100).round(2)
    return pd.DataFrame({"pattern": counts.index, "rows": counts.values, "pct": pct})


def noise(series: pd.Series) -> dict[str, int]:
    """Counts of the grime the brief warns about, for one text column."""
    s = series.astype("string")
    filled = s.dropna()
    return {
        "rows": len(s),
        "null": int(s.isna().sum()),
        "blank": int((filled.str.strip() == "").sum()),
        "leading_or_trailing_space": int((filled != filled.str.strip()).sum()),
        "has_upper_case": int((filled != filled.str.lower()).sum()),
        "distinct_raw": int(filled.nunique()),
        "distinct_cleaned": int(filled.str.strip().str.lower().nunique()),
    }
