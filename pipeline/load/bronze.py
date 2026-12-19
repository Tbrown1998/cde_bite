"""Load landing files into bronze with COPY INTO, one table per registry entry.

Every table in config/sources.yml lands under <source>/<table>/YYYY/MM/DD/*.parquet and
loads into CDEBITE_RAW.BRONZE.<SOURCE>__<TABLE>. The first load creates the table from
the files themselves (INFER_SCHEMA), with schema evolution on, so a new source column
shows up in bronze without a code change.

Bronze is append-only. COPY INTO remembers every file it loaded into a table for 64
days and never loads it twice, so running a load again is always safe. A file that
can't load is skipped whole (ON_ERROR = SKIP_FILE), and every file's result, loaded or
skipped, is written to CDEBITE_RAW.AUDIT.FILE_LOADS with the run ID. That table is my
quarantine list: nothing moves in S3, the bad file just stays out of bronze.

Every bronze row also gets three load columns:
  _LANDING_FILE       the file's path inside the landing bucket
  _LANDING_FILE_ROW   the row's number inside that file
  _LOADED_AT          when Snowflake started reading the file
The run ID isn't on each row: COPY can't add a constant column while it matches columns
by name. It lives per file in FILE_LOADS, which joins to bronze on _LANDING_FILE.
"""

from __future__ import annotations

import re
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field
from typing import Any, Protocol

from pipeline.load.targets import Target

DATABASE = "CDEBITE_RAW"
STAGE = f"{DATABASE}.LANDING.LANDING_FILES"
FILE_FORMAT = f"{DATABASE}.LANDING.PARQUET_FILES"
BRONZE = f"{DATABASE}.BRONZE"
FILE_LOADS = f"{DATABASE}.AUDIT.FILE_LOADS"

# Load columns added to every bronze table. The names start with _LANDING_ because the
# bootcamp files already carry their own _source_file column.
LOAD_COLUMNS: dict[str, tuple[str, str]] = {
    "_LANDING_FILE": ("VARCHAR", "METADATA$FILENAME"),
    "_LANDING_FILE_ROW": ("NUMBER", "METADATA$FILE_ROW_NUMBER"),
    "_LOADED_AT": ("TIMESTAMP_LTZ", "METADATA$START_SCAN_TIME"),
}

# Schema evolution applies one change per COPY. If a batch of files needs more,
# Snowflake says so and the next COPY applies the next change.
EVOLUTION_INCOMPLETE = "schema evolution is incomplete"
MAX_ATTEMPTS = 5

_SAFE = re.compile(r"^[A-Z_][A-Z0-9_$]*$")
_SAFE_PATH = re.compile(r"^[a-z0-9_/]+/$")


class Cursor(Protocol):
    description: Sequence[Any] | None
    sfqid: str | None

    def execute(self, sql: str, params: Any = None) -> Any: ...
    def executemany(self, sql: str, seq: Iterable[Any]) -> Any: ...
    def fetchall(self) -> list[tuple]: ...


@dataclass
class FileResult:
    file: str
    status: str
    rows_parsed: int = 0
    rows_loaded: int = 0
    errors_seen: int = 0
    first_error: str | None = None
    first_error_column: str | None = None


@dataclass
class TableResult:
    target: Target
    created: bool = False
    attempts: int = 0
    files: list[FileResult] = field(default_factory=list)
    query_ids: list[str] = field(default_factory=list)

    @property
    def loaded(self) -> list[FileResult]:
        return [f for f in self.files if f.status == "LOADED"]

    @property
    def skipped(self) -> list[FileResult]:
        """Files that didn't load on the last attempt that saw them."""
        last: dict[str, FileResult] = {}
        for f in self.files:
            last[f.file] = f
        return [f for f in last.values() if f.status != "LOADED"]

    @property
    def rows_loaded(self) -> int:
        return sum(f.rows_loaded for f in self.loaded)

    def summary(self) -> str:
        note = " (table created)" if self.created else ""
        line = (
            f"{self.target.bronze_table:<44} {len(self.loaded):>4} files "
            f"{self.rows_loaded:>9} rows  {len(self.skipped)} skipped{note}"
        )
        for f in self.skipped:
            line += f"\n    SKIPPED {f.file}: {f.first_error or f.status}"
        return line


def _ident(name: str) -> str:
    if not _SAFE.match(name):
        raise ValueError(f"unsafe Snowflake identifier: {name!r}")
    return name


def _path(path: str) -> str:
    if not _SAFE_PATH.match(path) or ".." in path:
        raise ValueError(f"unsafe stage path: {path!r}")
    return path


def relative_path(file: str) -> str:
    """COPY reports s3://bucket/a/b.parquet; METADATA$FILENAME is a/b.parquet. Keep the latter."""
    if file.startswith("s3://"):
        return file.split("/", 3)[3] if file.count("/") >= 3 else file
    return file


# ---- SQL ------------------------------------------------------------------------


def audit_table_sql() -> str:
    return f"""
CREATE TABLE IF NOT EXISTS {FILE_LOADS} (
    RUN_ID             VARCHAR NOT NULL COMMENT 'Airflow run ID, or manual__<UTC time>',
    SOURCE_NAME        VARCHAR NOT NULL COMMENT 'Source in config/sources.yml',
    TABLE_NAME         VARCHAR NOT NULL COMMENT 'Table in config/sources.yml',
    BRONZE_TABLE       VARCHAR NOT NULL COMMENT 'Fully qualified bronze table',
    FILE_NAME          VARCHAR NOT NULL COMMENT 'Path in landing, same as bronze _LANDING_FILE',
    STATUS             VARCHAR NOT NULL COMMENT 'LOADED, or LOAD_FAILED for a skipped file',
    ROWS_PARSED        NUMBER,
    ROWS_LOADED        NUMBER,
    ERRORS_SEEN        NUMBER,
    FIRST_ERROR        VARCHAR,
    FIRST_ERROR_COLUMN VARCHAR,
    ATTEMPT            NUMBER  NOT NULL COMMENT 'COPY attempt inside the run (schema evolution)',
    COPY_QUERY_ID      VARCHAR COMMENT 'Snowflake query ID of the COPY INTO',
    RECORDED_AT        TIMESTAMP_LTZ NOT NULL DEFAULT CURRENT_TIMESTAMP()
)
COMMENT = 'One row per landing file per COPY attempt. Skipped files are my quarantine list.'
""".strip()


def table_exists_sql(target: Target) -> str:
    # LIKE treats _ as a wildcard, so ensure_table still compares the exact name.
    return f"SHOW TABLES LIKE '{_ident(target.bronze_table)}' IN SCHEMA {BRONZE}"


def list_files_sql(target: Target) -> str:
    return f"LIST @{STAGE}/{_path(target.stage_path)} PATTERN = '.*[.]parquet'"


def create_table_sql(target: Target) -> str:
    """A table shaped like the files, built by INFER_SCHEMA over every file there is.

    Schema evolution and the load columns come right after, in table_settings_sql.

    IGNORE_CASE gives upper case column names, the same names schema evolution uses
    later with CASE_INSENSITIVE, so nothing in bronze needs double quotes. Every column
    is nullable: bronze takes rows as they come and silver decides what's required.
    """
    table = f"{BRONZE}.{_ident(target.bronze_table)}"
    return f"""
CREATE TABLE IF NOT EXISTS {table}
USING TEMPLATE (
    SELECT ARRAY_AGG(OBJECT_CONSTRUCT(
        'COLUMN_NAME', COLUMN_NAME, 'TYPE', TYPE, 'NULLABLE', TRUE
    )) WITHIN GROUP (ORDER BY ORDER_ID)
    FROM TABLE(INFER_SCHEMA(
        LOCATION => '@{STAGE}/{_path(target.stage_path)}',
        FILE_FORMAT => '{FILE_FORMAT}',
        IGNORE_CASE => TRUE
    ))
)
""".strip()


def table_settings_sql(target: Target) -> list[str]:
    """Run before every load, so a table made by hand or by an older loader gets fixed too."""
    table = f"{BRONZE}.{_ident(target.bronze_table)}"
    comment = f"Bronze copy of {target.source}.{target.table} from landing, append-only."
    return [
        f"ALTER TABLE {table} SET ENABLE_SCHEMA_EVOLUTION = TRUE COMMENT = '{comment}'",
        *(
            f"ALTER TABLE {table} ADD COLUMN IF NOT EXISTS {name} {sql_type}"
            for name, (sql_type, _) in LOAD_COLUMNS.items()
        ),
    ]


def copy_sql(target: Target) -> str:
    table = f"{BRONZE}.{_ident(target.bronze_table)}"
    metadata = ", ".join(f"{name} = {source}" for name, (_, source) in LOAD_COLUMNS.items())
    return f"""
COPY INTO {table}
FROM @{STAGE}/{_path(target.stage_path)}
FILE_FORMAT = (FORMAT_NAME = '{FILE_FORMAT}')
PATTERN = '.*[.]parquet'
MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
INCLUDE_METADATA = ({metadata})
ON_ERROR = SKIP_FILE
""".strip()


AUDIT_INSERT = f"""
INSERT INTO {FILE_LOADS} (
    RUN_ID, SOURCE_NAME, TABLE_NAME, BRONZE_TABLE, FILE_NAME, STATUS, ROWS_PARSED,
    ROWS_LOADED, ERRORS_SEEN, FIRST_ERROR, FIRST_ERROR_COLUMN, ATTEMPT, COPY_QUERY_ID
) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
""".strip()


# ---- Running it -------------------------------------------------------------------


def parse_copy_result(description: Sequence[Any] | None, rows: list[tuple]) -> list[FileResult]:
    """COPY returns one row per file, or a single status row when there was nothing new."""
    if not description:
        return []
    names = [d[0].lower() for d in description]
    if "file" not in names:
        return []  # "Copy executed with 0 files processed."
    out = []
    for row in rows:
        r = dict(zip(names, row, strict=False))
        out.append(
            FileResult(
                file=relative_path(str(r["file"])),
                status=str(r.get("status", "")).upper(),
                rows_parsed=int(r.get("rows_parsed") or 0),
                rows_loaded=int(r.get("rows_loaded") or 0),
                errors_seen=int(r.get("errors_seen") or 0),
                first_error=r.get("first_error"),
                first_error_column=r.get("first_error_column_name"),
            )
        )
    return out


def ensure_audit_table(cur: Cursor) -> None:
    cur.execute(audit_table_sql())


def ensure_table(cur: Cursor, target: Target) -> bool | None:
    """Create the bronze table if it's missing. True if created, None if there are no files yet."""
    cur.execute(table_exists_sql(target))
    names = [d[0].lower() for d in cur.description or []]
    col = names.index("name") if "name" in names else 1
    exists = any(str(r[col]).upper() == target.bronze_table for r in cur.fetchall())
    if not exists:
        cur.execute(list_files_sql(target))
        if not cur.fetchall():
            return None
        cur.execute(create_table_sql(target))
    for sql in table_settings_sql(target):
        cur.execute(sql)
    return not exists


def _needs_another_attempt(files: list[FileResult]) -> bool:
    return any(EVOLUTION_INCOMPLETE in (f.first_error or "").lower() for f in files)


def copy_table(cur: Cursor, target: Target, run_id: str) -> TableResult:
    result = TableResult(target=target)
    created = ensure_table(cur, target)
    if created is None:
        return result  # nothing landed for this table yet
    result.created = created

    for attempt in range(1, MAX_ATTEMPTS + 1):
        result.attempts = attempt
        try:
            cur.execute(copy_sql(target))
        except Exception as err:  # the connector raises ProgrammingError
            if EVOLUTION_INCOMPLETE in str(err).lower() and attempt < MAX_ATTEMPTS:
                continue
            raise
        query_id = cur.sfqid or ""
        result.query_ids.append(query_id)
        files = parse_copy_result(cur.description, cur.fetchall())
        result.files.extend(files)
        record_files(cur, target, run_id, files, attempt, query_id)
        if not _needs_another_attempt(files):
            break
    return result


def record_files(
    cur: Cursor,
    target: Target,
    run_id: str,
    files: list[FileResult],
    attempt: int,
    query_id: str,
) -> None:
    if not files:
        return
    cur.executemany(
        AUDIT_INSERT,
        [
            (
                run_id,
                target.source,
                target.table,
                f"{BRONZE}.{target.bronze_table}",
                f.file,
                f.status,
                f.rows_parsed,
                f.rows_loaded,
                f.errors_seen,
                (f.first_error or None) and f.first_error[:4000],
                f.first_error_column,
                attempt,
                query_id,
            )
            for f in files
        ],
    )


def load_targets(cur: Cursor, targets: Iterable[Target], run_id: str) -> list[TableResult]:
    ensure_audit_table(cur)
    return [copy_table(cur, t, run_id) for t in targets]
