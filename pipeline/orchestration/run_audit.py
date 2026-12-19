"""One row per pipeline run in CDEBITE_RAW.AUDIT.PIPELINE_RUNS.

The first task of every run writes the row as RUNNING, and the last one (an Airflow
teardown task, so it runs even when something upstream failed) sets the final status,
the failed tasks and what each source extracted and loaded. Both writes are a MERGE on
RUN_ID, so a retried or cleared task updates the same row instead of adding a second one.

FILE_LOADS has the per-file detail and joins on RUN_ID. dbt's results are in Elementary.
"""

from __future__ import annotations

import json
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from datetime import datetime
from typing import Any

PIPELINE_RUNS = "CDEBITE_RAW.AUDIT.PIPELINE_RUNS"

# A task that failed, and the tasks that never ran because of it. Only the first kind is
# listed in FAILED_TASKS; either kind makes the run FAILED.
FAILED = "failed"
NOT_RUN = "upstream_failed"


def table_sql() -> str:
    return f"""
CREATE TABLE IF NOT EXISTS {PIPELINE_RUNS} (
    RUN_ID           VARCHAR       NOT NULL COMMENT 'Airflow run ID, joins AUDIT.FILE_LOADS',
    DAG_ID           VARCHAR       NOT NULL,
    RUN_TYPE         VARCHAR       COMMENT 'scheduled, manual, backfill or asset_triggered',
    LOGICAL_DATE     TIMESTAMP_TZ  COMMENT 'The day the run is for (empty for some manual runs)',
    STATUS           VARCHAR       NOT NULL COMMENT 'RUNNING, SUCCESS or FAILED',
    STARTED_AT       TIMESTAMP_TZ  NOT NULL,
    FINISHED_AT      TIMESTAMP_TZ,
    DURATION_SECONDS NUMBER(10, 0),
    FAILED_TASKS     ARRAY         COMMENT 'Tasks that failed (not those that never ran after it)',
    ROWS_EXTRACTED   NUMBER(18, 0) COMMENT 'Rows dlt landed in S3, all sources',
    FILES_LOADED     NUMBER(18, 0) COMMENT 'Landing files COPY loaded into bronze',
    ROWS_LOADED      NUMBER(18, 0) COMMENT 'Rows COPY loaded into bronze',
    FILES_SKIPPED    NUMBER(18, 0) COMMENT 'Landing files COPY skipped (see FILE_LOADS)',
    SOURCES          VARIANT       COMMENT 'Per source: dlt load ID, rows extracted and loaded',
    FRESHNESS        VARIANT       COMMENT 'dbt source freshness result per source table',
    DBT_TARGET       VARCHAR       COMMENT 'dev, ci or prod',
    IMAGE_VERSION    VARCHAR       COMMENT 'Image the run used (Git commit for published images)',
    UPDATED_AT       TIMESTAMP_LTZ NOT NULL DEFAULT CURRENT_TIMESTAMP()
)
COMMENT = 'One row per Airflow run of my daily pipeline'
""".strip()


START_SQL = f"""
MERGE INTO {PIPELINE_RUNS} t
USING (SELECT %s AS RUN_ID, %s AS DAG_ID, %s AS RUN_TYPE, %s::TIMESTAMP_TZ AS LOGICAL_DATE,
              %s::TIMESTAMP_TZ AS STARTED_AT, %s AS DBT_TARGET, %s AS IMAGE_VERSION) s
ON t.RUN_ID = s.RUN_ID
WHEN MATCHED THEN UPDATE SET
    STATUS = 'RUNNING', FINISHED_AT = NULL, DURATION_SECONDS = NULL, FAILED_TASKS = NULL,
    IMAGE_VERSION = s.IMAGE_VERSION, UPDATED_AT = CURRENT_TIMESTAMP()
WHEN NOT MATCHED THEN INSERT
    (RUN_ID, DAG_ID, RUN_TYPE, LOGICAL_DATE, STATUS, STARTED_AT, DBT_TARGET, IMAGE_VERSION)
    VALUES (s.RUN_ID, s.DAG_ID, s.RUN_TYPE, s.LOGICAL_DATE, 'RUNNING', s.STARTED_AT,
            s.DBT_TARGET, s.IMAGE_VERSION)
""".strip()

FINISH_SQL = f"""
MERGE INTO {PIPELINE_RUNS} t
USING (SELECT %s AS RUN_ID, %s AS DAG_ID, %s AS STATUS, %s::TIMESTAMP_TZ AS STARTED_AT,
              %s::TIMESTAMP_TZ AS FINISHED_AT, PARSE_JSON(%s) AS FAILED_TASKS,
              %s::NUMBER AS ROWS_EXTRACTED, %s::NUMBER AS FILES_LOADED, %s::NUMBER AS ROWS_LOADED,
              %s::NUMBER AS FILES_SKIPPED, PARSE_JSON(%s) AS SOURCES, PARSE_JSON(%s) AS FRESHNESS,
              %s AS DBT_TARGET, %s AS IMAGE_VERSION) s
ON t.RUN_ID = s.RUN_ID
WHEN MATCHED THEN UPDATE SET
    STATUS = s.STATUS, FINISHED_AT = s.FINISHED_AT,
    DURATION_SECONDS = DATEDIFF('second', t.STARTED_AT, s.FINISHED_AT),
    FAILED_TASKS = s.FAILED_TASKS, ROWS_EXTRACTED = s.ROWS_EXTRACTED,
    FILES_LOADED = s.FILES_LOADED, ROWS_LOADED = s.ROWS_LOADED, FILES_SKIPPED = s.FILES_SKIPPED,
    SOURCES = s.SOURCES, FRESHNESS = s.FRESHNESS, UPDATED_AT = CURRENT_TIMESTAMP()
WHEN NOT MATCHED THEN INSERT
    (RUN_ID, DAG_ID, STATUS, STARTED_AT, FINISHED_AT, DURATION_SECONDS, FAILED_TASKS,
     ROWS_EXTRACTED, FILES_LOADED, ROWS_LOADED, FILES_SKIPPED, SOURCES, FRESHNESS, DBT_TARGET,
     IMAGE_VERSION)
    VALUES (s.RUN_ID, s.DAG_ID, s.STATUS, s.STARTED_AT, s.FINISHED_AT,
            DATEDIFF('second', s.STARTED_AT, s.FINISHED_AT), s.FAILED_TASKS, s.ROWS_EXTRACTED,
            s.FILES_LOADED, s.ROWS_LOADED, s.FILES_SKIPPED, s.SOURCES, s.FRESHNESS, s.DBT_TARGET,
            s.IMAGE_VERSION)
""".strip()


@dataclass
class RunRecord:
    run_id: str
    dag_id: str
    started_at: datetime
    finished_at: datetime
    task_states: Mapping[str, str | None]
    extracts: list[Mapping[str, Any]] = field(default_factory=list)
    loads: list[Mapping[str, Any]] = field(default_factory=list)
    freshness: Mapping[str, Any] | None = None
    dbt_target: str | None = None
    image_version: str | None = None
    skip_tasks: Iterable[str] = ()

    def _tasks_in(self, state: str) -> list[str]:
        skip = set(self.skip_tasks)
        return sorted(t for t, s in self.task_states.items() if s == state and t not in skip)

    @property
    def failed_tasks(self) -> list[str]:
        return self._tasks_in(FAILED)

    @property
    def status(self) -> str:
        return "FAILED" if self.failed_tasks or self._tasks_in(NOT_RUN) else "SUCCESS"

    @property
    def sources(self) -> dict[str, dict[str, Any]]:
        """Per source: dlt load IDs, rows extracted, files and rows loaded, skipped files.

        extracts: {"source", "load_id", "rows": {table: rows}}, one per extract task
        loads:    {"source", "tables": {bronze table: {"files_loaded", "rows_loaded",
                  "files_skipped"}}}, one per load task (the load CLI's JSON)
        """
        out: dict[str, dict[str, Any]] = {}

        def entry(source: str) -> dict[str, Any]:
            return out.setdefault(
                source,
                {"load_ids": [], "rows_extracted": 0, "files_loaded": 0, "rows_loaded": 0,
                 "files_skipped": []},
            )  # fmt: skip

        for e in self.extracts:
            s = entry(e["source"])
            if e.get("load_id"):
                s["load_ids"].append(e["load_id"])
            s["rows_extracted"] += sum(e.get("rows", {}).values())
        for ld in self.loads:
            s = entry(ld["source"])
            for t in ld.get("tables", {}).values():
                s["files_loaded"] += t.get("files_loaded", 0)
                s["rows_loaded"] += t.get("rows_loaded", 0)
                s["files_skipped"] += t.get("files_skipped", [])
        return out

    def totals(self) -> dict[str, int]:
        s = self.sources.values()
        return {
            "rows_extracted": sum(v["rows_extracted"] for v in s),
            "files_loaded": sum(v["files_loaded"] for v in s),
            "rows_loaded": sum(v["rows_loaded"] for v in s),
            "files_skipped": sum(len(v["files_skipped"]) for v in s),
        }

    def summary(self) -> dict[str, Any]:
        """What the Slack run summary and the task log show."""
        warnings = []
        if self.freshness and self.freshness.get("warn"):
            warnings.append("stale sources (warn): " + ", ".join(self.freshness["warn"]))
        return {
            "dag_id": self.dag_id,
            "run_id": self.run_id,
            "status": self.status,
            "duration_seconds": (self.finished_at - self.started_at).total_seconds(),
            "failed_tasks": self.failed_tasks,
            "tasks_not_run": len(self._tasks_in(NOT_RUN)),
            "warnings": warnings,
            **self.totals(),
        }


def start(
    cur: Any,
    run_id: str,
    dag_id: str,
    run_type: str | None,
    logical_date: datetime | None,
    started_at: datetime,
    dbt_target: str | None,
    image_version: str | None,
) -> None:
    cur.execute(table_sql())
    cur.execute(
        START_SQL,
        (
            run_id,
            dag_id,
            run_type,
            logical_date.isoformat() if logical_date else None,
            started_at.isoformat(),
            dbt_target,
            image_version,
        ),
    )


def finish(cur: Any, record: RunRecord) -> None:
    cur.execute(table_sql())
    t = record.totals()
    cur.execute(
        FINISH_SQL,
        (
            record.run_id,
            record.dag_id,
            record.status,
            record.started_at.isoformat(),
            record.finished_at.isoformat(),
            json.dumps(record.failed_tasks),
            t["rows_extracted"],
            t["files_loaded"],
            t["rows_loaded"],
            t["files_skipped"],
            json.dumps(record.sources),
            json.dumps(record.freshness) if record.freshness is not None else None,
            record.dbt_target,
            record.image_version,
        ),
    )
