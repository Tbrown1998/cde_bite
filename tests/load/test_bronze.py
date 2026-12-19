"""The bronze loader on a fake Snowflake cursor: the SQL it sends and how it reads COPY results.

The real COPY INTO runs in every daily pipeline run against my Snowflake account.
"""

from __future__ import annotations

from typing import Any

import pytest

from pipeline.extract.registry import load_registry
from pipeline.load import bronze
from pipeline.load.targets import target_for, targets

USERS = target_for("supabase", "users")
COPY_COLUMNS = [
    "file", "status", "rows_parsed", "rows_loaded", "error_limit", "errors_seen",
    "first_error", "first_error_line", "first_error_character", "first_error_column_name",
]  # fmt: skip


def copy_row(file: str, status: str = "LOADED", rows: int = 10, error: str | None = None) -> tuple:
    loaded = rows if status == "LOADED" else 0
    errors = 0 if status == "LOADED" else 1
    return (file, status, rows, loaded, 1, errors, error, None, None, None)


class FakeCursor:
    """Replays canned results: each statement that starts with a key gets the next result."""

    def __init__(self, table_exists: bool = True, files: int = 1, copies: list[Any] | None = None):
        self.table_exists = table_exists
        self.files = files
        self.copies = list(copies or [])
        self.sql: list[str] = []
        self.audit: list[tuple] = []
        self.description: list[tuple] | None = None
        self.sfqid: str | None = None
        self._rows: list[tuple] = []

    def execute(self, sql: str, params: Any = None) -> None:
        self.sql.append(sql)
        self.description, self._rows = None, []
        if sql.startswith("SHOW TABLES"):
            self.description = [("created_on",), ("name",)]
            self._rows = [("x", USERS.bronze_table)] if self.table_exists else []
        elif sql.startswith("LIST"):
            self.description = [("name",)]
            self._rows = [("s3://b/supabase/users/f.parquet",)] * self.files
        elif sql.startswith("CREATE TABLE IF NOT EXISTS CDEBITE_RAW.BRONZE"):
            self.table_exists = True
        elif sql.startswith("COPY INTO"):
            nxt = self.copies.pop(0)
            if isinstance(nxt, Exception):
                raise nxt
            self.sfqid = f"q{len(self.sql)}"
            if nxt:
                self.description = [(c,) for c in COPY_COLUMNS]
                self._rows = nxt
            else:
                self.description = [("status",)]
                self._rows = [("Copy executed with 0 files processed.",)]

    def executemany(self, sql: str, seq: Any) -> None:
        assert sql.startswith("INSERT INTO CDEBITE_RAW.AUDIT.FILE_LOADS")
        self.audit.extend(seq)

    def fetchall(self) -> list[tuple]:
        return self._rows


def test_every_registry_table_gets_its_own_bronze_table():
    reg = load_registry()
    all_targets = [t for s in reg.sources for t in targets(reg, s.name)]
    names = [t.bronze_table for t in all_targets]
    assert len(names) == len(set(names)) == 12
    assert "BOOTCAMP_S3__APP_EVENTS" in names
    assert all(t.stage_path == f"{t.source}/{t.table}/" for t in all_targets)


def test_unknown_table_fails_fast():
    with pytest.raises(KeyError):
        targets(load_registry(), "supabase", ["nope"])


def test_copy_sql_matches_by_name_skips_bad_files_and_stamps_load_columns():
    sql = bronze.copy_sql(USERS)
    assert "COPY INTO CDEBITE_RAW.BRONZE.SUPABASE__USERS" in sql
    assert "FROM @CDEBITE_RAW.LANDING.LANDING_FILES/supabase/users/" in sql
    assert "MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE" in sql
    assert "ON_ERROR = SKIP_FILE" in sql
    assert "_LANDING_FILE = METADATA$FILENAME" in sql
    assert "_LOADED_AT = METADATA$START_SCAN_TIME" in sql
    assert "FORCE" not in sql  # never reload a file Snowflake already loaded


def test_create_sql_infers_schema_and_settings_turn_evolution_on():
    sql = bronze.create_table_sql(USERS)
    assert "USING TEMPLATE" in sql and "INFER_SCHEMA" in sql
    assert "IGNORE_CASE => TRUE" in sql
    settings = bronze.table_settings_sql(USERS)
    assert "SET ENABLE_SCHEMA_EVOLUTION = TRUE" in settings[0]
    assert all("ADD COLUMN IF NOT EXISTS" in s for s in settings[1:])


@pytest.mark.parametrize("bad", ["users; drop", "a b", "x'y"])
def test_identifiers_are_checked(bad):
    t = bronze.Target("s", "t", bad.upper(), "s/t/")
    with pytest.raises(ValueError):
        bronze.copy_sql(t)


def test_first_run_creates_the_table_and_records_every_file():
    cur = FakeCursor(
        table_exists=False,
        copies=[
            [
                copy_row("s3://b/supabase/users/2026/12/11/a.parquet", rows=3),
                copy_row("s3://b/supabase/users/2026/12/11/b.parquet", "LOAD_FAILED", 0, "bad"),
            ]
        ],
    )
    (res,) = bronze.load_targets(cur, [USERS], "run1")
    assert res.created
    assert any(s.startswith("CREATE TABLE IF NOT EXISTS CDEBITE_RAW.AUDIT") for s in cur.sql)
    assert sum("ADD COLUMN IF NOT EXISTS" in s for s in cur.sql) == 3
    assert res.rows_loaded == 3
    assert [f.file for f in res.skipped] == ["supabase/users/2026/12/11/b.parquet"]
    assert [(a[0], a[4], a[5]) for a in cur.audit] == [
        ("run1", "supabase/users/2026/12/11/a.parquet", "LOADED"),
        ("run1", "supabase/users/2026/12/11/b.parquet", "LOAD_FAILED"),
    ]


def test_second_run_with_nothing_new_records_nothing():
    cur = FakeCursor(copies=[[]])
    (res,) = bronze.load_targets(cur, [USERS], "run2")
    assert not res.created and res.files == [] and cur.audit == []
    assert not any(s.startswith("CREATE TABLE IF NOT EXISTS CDEBITE_RAW.BRONZE") for s in cur.sql)


def test_table_with_no_files_yet_is_left_alone():
    cur = FakeCursor(table_exists=False, files=0)
    (res,) = bronze.load_targets(cur, [USERS], "run3")
    assert res.attempts == 0
    assert not any(
        s.startswith(("CREATE TABLE IF NOT EXISTS CDEBITE_RAW.BRONZE", "COPY")) for s in cur.sql
    )


def test_incomplete_schema_evolution_runs_copy_again():
    f = "s3://b/supabase/users/2026/12/11/a.parquet"
    msg = "Schema evolution is incomplete. Please retry."
    cur = FakeCursor(copies=[[copy_row(f, "LOAD_FAILED", 0, msg)], [copy_row(f, rows=5)]])
    (res,) = bronze.load_targets(cur, [USERS], "run4")
    assert res.attempts == 2
    assert res.skipped == [] and res.rows_loaded == 5
    assert [a[11] for a in cur.audit] == [1, 2]


def test_incomplete_evolution_raised_as_error_is_retried_too():
    f = "s3://b/supabase/users/2026/12/11/a.parquet"
    cur = FakeCursor(copies=[RuntimeError("Schema evolution is incomplete"), [copy_row(f)]])
    (res,) = bronze.load_targets(cur, [USERS], "run5")
    assert res.attempts == 2 and len(res.loaded) == 1


def test_other_copy_errors_are_raised():
    cur = FakeCursor(copies=[RuntimeError("Insufficient privileges")])
    with pytest.raises(RuntimeError, match="Insufficient"):
        bronze.load_targets(cur, [USERS], "run6")


def test_relative_path_matches_metadata_filename():
    assert (
        bronze.relative_path("s3://bkt/sheets/x/2026/12/11/a.parquet")
        == "sheets/x/2026/12/11/a.parquet"
    )
    assert bronze.relative_path("sheets/x/a.parquet") == "sheets/x/a.parquet"
