"""How my Airflow DAG starts the pipeline's work. Runs in Airflow's own Python.

Airflow only orchestrates. Every piece of data work runs as a separate process from its
own Python environment, never inside Airflow's:

  /opt/pipeline-venv   python -m extract | load | orchestration   (dlt, Snowflake, SSM, Slack)
  /opt/dbt-venv        dbt                                         (dbt-core, dbt-snowflake)

A command prints its result as one JSON line on stdout; Airflow keeps it as the task's
XCom. A non-zero exit fails the task, with the end of stderr in the error.

This module uses only the standard library and PyYAML (which Airflow already has), so
the DAG imports nothing from the pipeline's environment.
"""

from __future__ import annotations

import json
import logging
import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yaml

log = logging.getLogger(__name__)

HOME = Path(os.environ.get("CDEBITE_HOME", Path(__file__).resolve().parents[1]))
REGISTRY = HOME / "config" / "sources.yml"
STDERR_TAIL = 3000

# Failure drills: a run triggered with the DAG's "drill" param breaks one thing on purpose,
# in the place it would really break, and the rest of the run reacts as it would for real.
#   bad_credential  one extract signs in with a broken secret (DRILL_TABLES)
#   stale_data      the loads are skipped and the freshness limits drop to one minute
#   failing_test    a dbt test on silver refunds fails (dbt var cdebite_drill)
DRILLS = ("bad_credential", "stale_data", "failing_test")
DRILL_ENV = "CDEBITE_DRILL"
DRILL_TABLES = {"bad_credential": "bootcamp_s3.app_events"}


def pipeline_python() -> str:
    return str(Path(os.environ.get("PIPELINE_VENV", "/opt/pipeline-venv")) / "bin" / "python")


def dbt_executable() -> str:
    return str(Path(os.environ.get("DBT_VENV", "/opt/dbt-venv")) / "bin" / "dbt")


def dbt_project_dir() -> Path:
    return Path(os.environ.get("DBT_PROJECT_DIR", str(HOME / "dbt")))


# ---- The registry, read as plain YAML (its rules are checked in CI by extract.registry) ----


@dataclass(frozen=True)
class TableSpec:
    source: str
    name: str
    load: str  # incremental | full_refresh_append | new_files

    @property
    def full_copy(self) -> bool:
        """Lands a full copy every run, so there is always something to load."""
        return self.load == "full_refresh_append"


def registry_tables(path: Path = REGISTRY) -> dict[str, list[TableSpec]]:
    """Source name -> its tables, in registry order."""
    with path.open(encoding="utf-8") as f:
        data = yaml.safe_load(f)
    return {
        s["name"]: [TableSpec(s["name"], t["name"], t["load"]) for t in s["tables"]]
        for s in data["sources"]
    }


# ---- Running a command in the pipeline's environment -------------------------------


def last_json_line(stdout: str) -> dict[str, Any]:
    """The command's result: the last line of stdout that is a JSON object."""
    for line in reversed(stdout.strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                return json.loads(line)
            except json.JSONDecodeError:
                continue
    raise RuntimeError("the command printed no JSON result")


def run_pipeline(
    args: list[str], stdin: dict[str, Any] | None = None, env: dict[str, str] | None = None
) -> dict[str, Any]:
    """Run `python <args>` in the pipeline's environment and return its JSON result.

    env adds variables on top of Airflow's own environment (a drill switch, for example).
    """
    cmd = [pipeline_python(), *args]
    log.info("running %s", " ".join(cmd))
    proc = subprocess.run(  # noqa: S603 (fixed executable, arguments from my own DAG)
        cmd,
        input=json.dumps(stdin) if stdin is not None else None,
        capture_output=True,
        text=True,
        check=False,
        cwd=HOME,
        env={**os.environ, **env} if env else None,
    )
    if proc.stderr:
        log.info("stderr:\n%s", proc.stderr[-STDERR_TAIL:])
    if proc.returncode != 0:
        raise RuntimeError(
            f"{' '.join(args[:4])} exited with {proc.returncode}:\n{proc.stderr[-STDERR_TAIL:]}"
        )
    result = last_json_line(proc.stdout)
    log.info("result: %s", json.dumps(result)[:2000])
    return result


def extract_table(source: str, table: str, drill: str = "") -> dict[str, Any]:
    """dlt extract of one table. drill="bad_credential" makes the extract sign in to its
    source with a broken secret (extract/ reads CDEBITE_DRILL), so the source itself
    rejects it."""
    return run_pipeline(
        ["-m", "extract", "run", source, "--tables", table, "--json"],
        env={DRILL_ENV: drill} if drill else None,
    )


def load_table(source: str, table: str, run_id: str) -> dict[str, Any]:
    return run_pipeline(
        ["-m", "load", "run", source, "--tables", table, "--run-id", run_id, "--json"]
    )


def landed_rows(extract_result: dict[str, Any] | None) -> int:
    if not extract_result:
        return 0
    return sum(int(n) for n in extract_result.get("rows", {}).values())


# ---- dbt source freshness ------------------------------------------------------------

# The freshness limits in dbt's source YAML are dbt vars (26 h warn, 50 h error by
# default). The stale data drill tightens them to one minute, so the real check trips on
# real data in a run that skipped its loads, without waiting two days.
STALE_DATA_DRILL_VARS = {
    "freshness_period": "minute",
    "freshness_warn_after": 1,
    "freshness_error_after": 1,
}


def read_freshness(sources_json: dict[str, Any]) -> dict[str, list[str]]:
    """dbt's sources.json in short: which source tables passed, warned or errored."""
    out: dict[str, list[str]] = {"pass": [], "warn": [], "error": []}
    for r in sources_json.get("results", []):
        name = r["unique_id"].removeprefix("source.cde_bite.")
        status = r.get("status", "error")
        out["error" if status == "runtime error" else status].append(name)
    return {k: sorted(v) for k, v in out.items()}


def freshness_command(project: Path, drill: str = "") -> list[str]:
    cmd = [
        dbt_executable(),
        "source",
        "freshness",
        "--project-dir",
        str(project),
        "--profiles-dir",
        os.environ.get("DBT_PROFILES_DIR", str(project)),
    ]
    if drill == "stale_data":
        cmd += ["--vars", json.dumps(STALE_DATA_DRILL_VARS)]
    return cmd


def check_freshness(drill: str = "") -> dict[str, list[str]]:
    """dbt source freshness on the sources that land a full copy every run.

    Couriers and the four sheets declare warn_after 26 h and error_after 50 h on
    _LOADED_AT. An error means a load stopped bringing data even though it reported
    success, so the task fails and dbt doesn't build gold on stale inputs.
    """
    workdir = Path(tempfile.mkdtemp(prefix="dbt-freshness-"))
    env = {
        **os.environ,
        "DBT_TARGET_PATH": str(workdir / "target"),
        "DBT_LOG_PATH": str(workdir / "logs"),
    }
    cmd = freshness_command(dbt_project_dir(), drill)
    try:
        proc = subprocess.run(cmd, env=env, capture_output=True, text=True, check=False)  # noqa: S603
        log.info("%s", proc.stdout[-6000:])
        results_file = workdir / "target" / "sources.json"
        if not results_file.exists():
            raise RuntimeError(f"dbt source freshness wrote no results:\n{proc.stderr[-2000:]}")
        result = read_freshness(json.loads(results_file.read_text()))
    finally:
        shutil.rmtree(workdir, ignore_errors=True)
    if result["error"] or proc.returncode not in (0, 1):
        raise RuntimeError(
            f"stale or unreadable sources: {', '.join(result['error']) or proc.returncode}"
        )
    return result


# ---- Failure alerts (Airflow on_failure_callback) -----------------------------------


def on_task_failure(context: Any) -> None:
    """Runs once a task has used up its retries: posts it to Slack through the pipeline CLI.

    A failed alert is logged and never raised, so it can't hide the task's own error.
    """
    ti = context.get("ti") or context.get("task_instance")
    map_label = getattr(ti, "rendered_map_index", None)
    if map_label is None and getattr(ti, "map_index", -1) not in (None, -1):
        map_label = str(ti.map_index)
    exc = context.get("exception")
    fields = {
        "dag_id": getattr(ti, "dag_id", None),
        "task_id": getattr(ti, "task_id", None),
        "run_id": context.get("run_id") or getattr(ti, "run_id", None),
        "try_number": getattr(ti, "try_number", None),
        "error": str(exc) if exc else None,
        "log_url": getattr(ti, "log_url", None),
        "map_label": map_label,
    }
    try:
        run_pipeline(["-m", "orchestration", "alert-task"], stdin=fields)
    except Exception as e:  # an alert must never fail the callback
        log.warning("Slack alert not sent: %s", e)
