"""Command line for the run audit and Slack alerts. Airflow calls it; it reads JSON on stdin.

    python -m orchestration audit-start   < {"run_id", "dag_id", "run_type", "logical_date",
                                             "started_at", "dbt_target", "image_version"}
    python -m orchestration audit-finish  < {"run_id", "dag_id", "started_at", "finished_at",
                                             "task_states", "extracts", "loads", "freshness",
                                             "dbt_target", "image_version", "skip_tasks"}
    python -m orchestration alert-task    < {"dag_id", "task_id", "run_id", "try_number",
                                             "error", "log_url", "map_label"}

Each prints one JSON line. audit-finish also posts the run summary to Slack. The audit
signs in to Snowflake as LOADER (workload identity), like the bronze loader.
"""

from __future__ import annotations

import argparse
import json
import logging
import sys
from datetime import datetime
from typing import Any

from orchestration import alerts, run_audit


def _when(value: str | None) -> datetime | None:
    return datetime.fromisoformat(value) if value else None


def audit_start(data: dict[str, Any]) -> dict[str, Any]:
    from load.connection import connect

    with connect(data["run_id"]) as conn, conn.cursor() as cur:
        run_audit.start(
            cur,
            run_id=data["run_id"],
            dag_id=data["dag_id"],
            run_type=data.get("run_type"),
            logical_date=_when(data.get("logical_date")),
            started_at=_when(data["started_at"]),
            dbt_target=data.get("dbt_target"),
            image_version=data.get("image_version"),
        )
    return {"run_id": data["run_id"], "status": "RUNNING"}


def audit_finish(data: dict[str, Any]) -> dict[str, Any]:
    from load.connection import connect

    record = run_audit.RunRecord(
        run_id=data["run_id"],
        dag_id=data["dag_id"],
        started_at=_when(data["started_at"]),
        finished_at=_when(data["finished_at"]),
        task_states=data.get("task_states", {}),
        extracts=data.get("extracts", []),
        loads=data.get("loads", []),
        freshness=data.get("freshness"),
        dbt_target=data.get("dbt_target"),
        image_version=data.get("image_version"),
        skip_tasks=data.get("skip_tasks", []),
    )
    with connect(data["run_id"]) as conn, conn.cursor() as cur:
        run_audit.finish(cur, record)
    summary = record.summary()
    summary["slack_sent"] = alerts.post(alerts.run_summary_text(summary))
    return summary


def alert_task(data: dict[str, Any]) -> dict[str, Any]:
    text = alerts.task_failure_text(
        dag_id=data.get("dag_id", "unknown DAG"),
        task_id=data.get("task_id", "unknown task"),
        run_id=data.get("run_id", "unknown run"),
        try_number=data.get("try_number"),
        error=data.get("error"),
        log_url=data.get("log_url"),
        map_label=data.get("map_label"),
    )
    return {"slack_sent": alerts.post(text)}


COMMANDS = {"audit-start": audit_start, "audit-finish": audit_finish, "alert-task": alert_task}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m orchestration", description=__doc__.split("\n")[0]
    )
    parser.add_argument("command", choices=sorted(COMMANDS))
    args = parser.parse_args(argv)
    # Logs go to stderr, which Airflow copies into the task log; stdout is the JSON result.
    logging.basicConfig(level=logging.INFO, stream=sys.stderr, format="%(levelname)s %(message)s")
    result = COMMANDS[args.command](json.load(sys.stdin))
    print(json.dumps(result, default=str))
    return 0


if __name__ == "__main__":
    sys.exit(main())
