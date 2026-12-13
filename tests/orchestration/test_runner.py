"""The Airflow side of the pipeline: reading the registry, results and freshness."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

from orchestration import runner

POOLS = Path(__file__).resolve().parents[2] / "docker" / "pools.json"


def test_registry_tables_follow_the_registry() -> None:
    tables = runner.registry_tables()
    assert list(tables) == ["supabase", "bootcamp_s3", "sheets"]
    assert [t.name for t in tables["supabase"]][:2] == ["users", "restaurants"]
    couriers = next(t for t in tables["supabase"] if t.name == "couriers")
    assert couriers.full_copy
    assert not tables["bootcamp_s3"][0].full_copy


def test_every_source_has_a_one_slot_pool() -> None:
    pools = json.loads(POOLS.read_text())
    for source in runner.registry_tables():
        assert pools[f"dlt_{source}"]["slots"] == 1


def test_last_json_line_skips_log_lines() -> None:
    out = 'dlt says hello\n{"rows": {"users": 3}}\nnot json {\n'
    assert runner.last_json_line(out) == {"rows": {"users": 3}}
    with pytest.raises(RuntimeError):
        runner.last_json_line("no result here\n")


def test_landed_rows() -> None:
    assert runner.landed_rows({"rows": {"a": 2, "b": 3}}) == 5
    assert runner.landed_rows({"rows": {}}) == 0
    assert runner.landed_rows(None) == 0


def test_run_pipeline_returns_the_result_and_raises_on_failure(monkeypatch) -> None:
    monkeypatch.setattr(runner, "pipeline_python", lambda: sys.executable)
    ok = runner.run_pipeline(["-c", "import json,sys; print(json.dumps(json.load(sys.stdin)))"],
                             stdin={"a": 1})  # fmt: skip
    assert ok == {"a": 1}
    with pytest.raises(RuntimeError, match="exited with 2"):
        runner.run_pipeline(["-c", "import sys; sys.stderr.write('bad'); sys.exit(2)"])


def test_read_freshness_groups_dbt_results() -> None:
    sources_json = {
        "results": [
            {"unique_id": "source.cde_bite.sheets.courier_shifts_incentives", "status": "pass"},
            {"unique_id": "source.cde_bite.supabase.couriers", "status": "warn"},
            {"unique_id": "source.cde_bite.sheets.marketing_campaigns_promos", "status": "error"},
            {
                "unique_id": "source.cde_bite.sheets.support_refunds_disputes",
                "status": "runtime error",
            },
        ]
    }
    assert runner.read_freshness(sources_json) == {
        "pass": ["sheets.courier_shifts_incentives"],
        "warn": ["supabase.couriers"],
        "error": ["sheets.marketing_campaigns_promos", "sheets.support_refunds_disputes"],
    }


def test_alert_task_command_prints_one_json_result(monkeypatch, capsys) -> None:
    import io

    from orchestration import __main__ as cli

    monkeypatch.setenv("CDEBITE_SLACK_ALERTS", "off")
    monkeypatch.setattr(sys, "stdin", io.StringIO(json.dumps({"task_id": "sheets.x.extract"})))
    assert cli.main(["alert-task"]) == 0
    assert json.loads(capsys.readouterr().out) == {"slack_sent": False}


def test_drills_are_params_the_dag_offers() -> None:
    assert set(runner.DRILLS) == {"bad_credential", "stale_data", "failing_test"}
    source, table = runner.DRILL_TABLES["bad_credential"].split(".")
    assert table in [t.name for t in runner.registry_tables()[source]]


def test_extract_passes_the_drill_only_when_asked(monkeypatch) -> None:
    calls = []
    monkeypatch.setattr(
        runner, "run_pipeline", lambda args, stdin=None, env=None: calls.append(env)
    )
    runner.extract_table("sheets", "marketing_campaigns_promos")
    runner.extract_table("bootcamp_s3", "app_events", "bad_credential")
    assert calls == [None, {"CDEBITE_DRILL": "bad_credential"}]


def test_run_pipeline_adds_env_on_top_of_its_own(monkeypatch) -> None:
    monkeypatch.setattr(runner, "pipeline_python", lambda: sys.executable)
    monkeypatch.setenv("KEEP_ME", "yes")
    code = (
        "import json, os; "
        "print(json.dumps({k: os.environ.get(k) for k in ('KEEP_ME', 'CDEBITE_DRILL')}))"
    )
    assert runner.run_pipeline(["-c", code], env={"CDEBITE_DRILL": "x"}) == {
        "KEEP_ME": "yes",
        "CDEBITE_DRILL": "x",
    }


def test_freshness_limits_only_tighten_in_the_stale_data_drill(tmp_path) -> None:
    assert "--vars" not in runner.freshness_command(tmp_path)
    assert "--vars" not in runner.freshness_command(tmp_path, "bad_credential")
    cmd = runner.freshness_command(tmp_path, "stale_data")
    assert json.loads(cmd[cmd.index("--vars") + 1]) == {
        "freshness_period": "minute",
        "freshness_warn_after": 1,
        "freshness_error_after": 1,
    }
