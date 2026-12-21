"""How the DAG starts work: each step runs as a process in /opt/pipeline-venv or
/opt/dbt-venv and prints one JSON line (the task's XCom). Stdlib + PyYAML only, so
Airflow imports nothing from the pipeline."""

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

HOME = Path(os.environ.get("CDEBITE_HOME", Path(__file__).resolve().parents[2]))
REGISTRY = HOME / "pipeline" / "sources.yml"
STDERR_TAIL = 3000


def pipeline_python() -> str:
    return str(Path(os.environ.get("PIPELINE_VENV", "/opt/pipeline-venv")) / "bin" / "python")


def dbt_executable() -> str:
    return str(Path(os.environ.get("DBT_VENV", "/opt/dbt-venv")) / "bin" / "dbt")


def dbt_project_dir() -> Path:
    return Path(os.environ.get("DBT_PROJECT_DIR", str(HOME / "dbt")))


@dataclass(frozen=True)
class TableSpec:
    source: str
    name: str
    load: str

    @property
    def full_copy(self) -> bool:
        return self.load == "full_refresh_append"


def registry_tables(path: Path = REGISTRY) -> dict[str, list[TableSpec]]:
    with path.open(encoding="utf-8") as f:
        data = yaml.safe_load(f)
    return {
        s["name"]: [TableSpec(s["name"], t["name"], t["load"]) for t in s["tables"]]
        for s in data["sources"]
    }


def last_json_line(stdout: str) -> dict[str, Any]:
    """The last line of stdout that is a JSON object."""
    for line in reversed(stdout.strip().splitlines()):
        line = line.strip()
        if line.startswith("{"):
            try:
                return json.loads(line)
            except json.JSONDecodeError:
                continue
    raise RuntimeError("the command printed no JSON result")


def run_pipeline(args: list[str], stdin: dict[str, Any] | None = None) -> dict[str, Any]:
    cmd = [pipeline_python(), *args]
    log.info("running %s", " ".join(cmd))
    proc = subprocess.run(  # noqa: S603
        cmd,
        input=json.dumps(stdin) if stdin is not None else None,
        capture_output=True,
        text=True,
        check=False,
        cwd=HOME,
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


def extract_table(source: str, table: str) -> dict[str, Any]:
    return run_pipeline(["-m", "pipeline.extract", "run", source, "--tables", table, "--json"])


def load_table(source: str, table: str, run_id: str) -> dict[str, Any]:
    return run_pipeline(
        ["-m", "pipeline.load", "run", source, "--tables", table, "--run-id", run_id, "--json"]
    )


def landed_rows(extract_result: dict[str, Any] | None) -> int:
    if not extract_result:
        return 0
    return sum(int(n) for n in extract_result.get("rows", {}).values())


def read_freshness(sources_json: dict[str, Any]) -> dict[str, list[str]]:
    out: dict[str, list[str]] = {"pass": [], "warn": [], "error": []}
    for r in sources_json.get("results", []):
        name = r["unique_id"].removeprefix("source.cde_bite.")
        status = r.get("status", "error")
        out["error" if status == "runtime error" else status].append(name)
    return {k: sorted(v) for k, v in out.items()}


def freshness_command(project: Path) -> list[str]:
    cmd = [
        dbt_executable(),
        "source",
        "freshness",
        "--project-dir",
        str(project),
        "--profiles-dir",
        os.environ.get("DBT_PROFILES_DIR", str(project)),
    ]
    return cmd


def check_freshness() -> dict[str, list[str]]:
    """Freshness on the full-copy sources. An error means loads stopped bringing data,
    so gold isn't built on stale inputs."""
    workdir = Path(tempfile.mkdtemp(prefix="dbt-freshness-"))
    env = {
        **os.environ,
        "DBT_TARGET_PATH": str(workdir / "target"),
        "DBT_LOG_PATH": str(workdir / "logs"),
    }
    cmd = freshness_command(dbt_project_dir())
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


def on_task_failure(context: Any) -> None:
    """on_failure_callback: post to Slack. Never raises, so it can't hide the task's error."""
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
        run_pipeline(["-m", "pipeline.orchestration", "alert-task"], stdin=fields)
    except Exception as e:
        log.warning("Slack alert not sent: %s", e)
