"""The run audit and Slack messages, without Airflow, Snowflake or Slack."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

from pipeline.orchestration import alerts, run_audit

START = datetime(2026, 12, 12, 2, 0, tzinfo=UTC)


class FakeCursor:
    def __init__(self) -> None:
        self.calls: list[tuple[str, tuple | None]] = []

    def execute(self, sql: str, params: tuple | None = None) -> None:
        self.calls.append((sql, params))


def record(states: dict[str, str], **kw) -> run_audit.RunRecord:
    return run_audit.RunRecord(
        run_id="scheduled__2026-12-12T02:00:00+00:00",
        dag_id="cdebite_daily",
        started_at=START,
        finished_at=START + timedelta(minutes=12),
        task_states=states,
        **kw,
    )


def test_success_when_every_task_succeeded() -> None:
    r = record({"start_run": "success", "source.extract_0": "success", "finish_run": "running"})
    assert r.status == "SUCCESS"
    assert r.failed_tasks == []


def test_failed_lists_only_the_task_that_failed() -> None:
    r = record(
        {
            "sheets.promos.extract": "failed",
            "sheets.promos.load": "upstream_failed",
            "check_freshness": "upstream_failed",
            "finish_run": "running",
        }
    )
    assert r.status == "FAILED"
    assert r.failed_tasks == ["sheets.promos.extract"]
    assert r.summary()["tasks_not_run"] == 2


def test_a_skipped_task_is_not_a_failure() -> None:
    assert record({"dbt.dbt_producer_watcher": "skipped"}).status == "SUCCESS"


def test_ignores_the_tasks_it_is_told_to() -> None:
    r = record({"finish_run": "failed"}, skip_tasks=["finish_run"])
    assert r.status == "SUCCESS"


def test_totals_add_up_extracts_and_loads_per_source() -> None:
    r = record(
        {},
        extracts=[
            {"source": "supabase", "load_id": "1.1", "rows": {"orders": 10, "users": 5}},
            {"source": "sheets", "load_id": "1.2", "rows": {"promos": 3}},
        ],
        loads=[
            {
                "source": "supabase",
                "table": "orders",
                "tables": {"SUPABASE__ORDERS": {"files_loaded": 2, "rows_loaded": 15,
                                                "files_skipped": []}},
            },
            {
                "source": "sheets",
                "table": "promos",
                "tables": {"SHEETS__PROMOS": {"files_loaded": 1, "rows_loaded": 3,
                                              "files_skipped": ["a.parquet"]}},
            },
        ],
    )  # fmt: skip
    assert r.totals() == {
        "rows_extracted": 18,
        "files_loaded": 3,
        "rows_loaded": 18,
        "files_skipped": 1,
    }
    assert r.sources["supabase"]["load_ids"] == ["1.1"]


def test_start_and_finish_merge_on_run_id() -> None:
    cur = FakeCursor()
    run_audit.start(cur, "r1", "cdebite_daily", "manual", None, START, "dev", "abc123")
    run_audit.finish(cur, record({"x": "success"}))
    sqls = [s for s, _ in cur.calls]
    assert sqls[0].startswith("CREATE TABLE IF NOT EXISTS CDEBITE_RAW.AUDIT.PIPELINE_RUNS")
    assert sqls[1].startswith("MERGE INTO CDEBITE_RAW.AUDIT.PIPELINE_RUNS")
    assert sqls[3].startswith("MERGE INTO CDEBITE_RAW.AUDIT.PIPELINE_RUNS")
    # one bind per %s, values never formatted into the SQL
    for sql, params in cur.calls[1::2]:
        assert sql.count("%s") == len(params)
    assert cur.calls[3][1][2] == "SUCCESS"


def test_task_failure_text_has_task_run_error_and_log() -> None:
    text = alerts.task_failure_text(
        "cdebite_daily",
        "source.extract",
        "r1",
        3,
        RuntimeError("boom " * 500),
        "http://x/log",
        "sheets",
    )
    assert "*source.extract [sheets]*" in text
    assert "attempt 3" in text
    assert "<http://x/log|Open the log>" in text
    assert len(text) < 900  # long errors are cut


def test_run_summary_text_flags_skipped_files_and_failures() -> None:
    summary = record(
        {"sheets.promos.extract": "failed", "check_freshness": "upstream_failed"},
        loads=[{"source": "sheets", "tables": {"SHEETS__X": {"files_skipped": ["a"]}}}],
        freshness={"pass": [], "warn": ["sheets.x"], "error": []},
    ).summary()
    text = alerts.run_summary_text(summary)
    assert text.startswith(":red_circle: *cdebite_daily* failed")
    assert "in 12.0 min" in text
    assert "`sheets.promos.extract`" in text
    assert "1 downstream tasks did not run" in text
    assert "1 landing file(s) skipped" in text
    assert "stale sources (warn): sheets.x" in text


def test_post_never_raises(monkeypatch) -> None:
    monkeypatch.setenv("CDEBITE_SLACK_ALERTS", "on")

    def broken() -> str:
        raise RuntimeError("no SSM here")

    monkeypatch.setattr(alerts, "webhook_url", broken)
    assert alerts.post("hello") is False


def test_post_can_be_switched_off(monkeypatch) -> None:
    monkeypatch.setenv("CDEBITE_SLACK_ALERTS", "off")
    assert alerts.post("hello", url="https://hooks.slack.com/services/x") is False


def test_webhook_must_be_slack(monkeypatch) -> None:
    import pipeline.extract.secrets

    monkeypatch.setattr(
        pipeline.extract.secrets, "secret", lambda path: "https://evil.example.com/x"
    )
    try:
        alerts.webhook_url()
    except ValueError as e:
        assert "not a Slack webhook" in str(e)
    else:
        raise AssertionError("a non-Slack URL was accepted")
