"""Slack messages for my pipeline: an alert per failed task and a summary per run.

The webhook URL is a secret in SSM Parameter Store (slack/alerts_webhook_url under
SSM_PREFIX), read when a message is sent and never stored. Posting to Slack must never
break the pipeline, so every function here logs a problem and returns False instead of
raising.
"""

from __future__ import annotations

import json
import logging
import os
import urllib.request
from collections.abc import Mapping
from typing import Any

log = logging.getLogger(__name__)

WEBHOOK_SECRET = "slack/alerts_webhook_url"  # noqa: S105 (a parameter name, not a secret)
SLACK_HOST = "https://hooks.slack.com/"
MAX_ERROR_CHARS = 600


def webhook_url() -> str:
    from extract.secrets import secret

    url = secret(WEBHOOK_SECRET).strip()
    if not url.startswith(SLACK_HOST):
        raise ValueError(f"{WEBHOOK_SECRET} is not a Slack webhook URL")
    return url


def post(text: str, url: str | None = None) -> bool:
    """Send one message. True when Slack accepted it."""
    if os.environ.get("CDEBITE_SLACK_ALERTS", "on").lower() == "off":
        log.info("Slack alerts are off (CDEBITE_SLACK_ALERTS=off); message not sent:\n%s", text)
        return False
    try:
        target = url or webhook_url()
        body = json.dumps({"text": text, "unfurl_links": False}).encode()
        req = urllib.request.Request(  # noqa: S310 (the URL is checked to be https://hooks.slack.com/)
            target, data=body, headers={"Content-Type": "application/json"}, method="POST"
        )
        with urllib.request.urlopen(req, timeout=10) as resp:  # noqa: S310
            ok = resp.status == 200
    except Exception as exc:  # a failed alert must not fail the task that sent it
        log.warning("Slack alert not sent: %s", exc)
        return False
    log.info("Slack alert sent (HTTP 200)" if ok else "Slack alert refused")
    return ok


def _short(text: str, limit: int = MAX_ERROR_CHARS) -> str:
    text = " ".join(str(text).split())
    return text if len(text) <= limit else text[: limit - 3] + "..."


def task_failure_text(
    dag_id: str,
    task_id: str,
    run_id: str,
    try_number: int | None,
    error: Any,
    log_url: str | None,
    map_label: str | None = None,
) -> str:
    task = f"{task_id} [{map_label}]" if map_label else task_id
    lines = [
        f":red_circle: *{dag_id}* failed at *{task}*",
        f"Run `{run_id}`, attempt {try_number or 1}",
        f"> {_short(error) if error else 'no error message'}",
    ]
    if log_url:
        lines.append(f"<{log_url}|Open the log>")
    return "\n".join(lines)


def run_summary_text(summary: Mapping[str, Any]) -> str:
    """One message per run, from the record the run audit writes (orchestration.run_audit)."""
    status = summary["status"]
    icon = {"SUCCESS": ":large_green_circle:", "FAILED": ":red_circle:"}.get(
        status, ":white_circle:"
    )
    lines = [f"{icon} *{summary['dag_id']}* {status.lower()}: run `{summary['run_id']}`"]
    if summary.get("duration_seconds") is not None:
        lines[0] += f" in {round(summary['duration_seconds'] / 60, 1)} min"
    lines.append(
        f"Extracted {summary.get('rows_extracted', 0):,} rows, loaded "
        f"{summary.get('files_loaded', 0):,} files "
        f"({summary.get('rows_loaded', 0):,} rows) into bronze"
    )
    if summary.get("failed_tasks"):
        lines.append("Failed: " + ", ".join(f"`{t}`" for t in summary["failed_tasks"]))
    if summary.get("tasks_not_run"):
        lines.append(f"{summary['tasks_not_run']} downstream tasks did not run")
    if summary.get("files_skipped"):
        lines.append(
            f":warning: {summary['files_skipped']} landing file(s) skipped by COPY, "
            "see CDEBITE_RAW.AUDIT.FILE_LOADS"
        )
    for note in summary.get("warnings", []):
        lines.append(f":warning: {note}")
    return "\n".join(lines)
