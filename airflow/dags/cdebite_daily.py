"""
### CDEBite daily pipeline

Every day at 02:00 Lisbon time. Airflow only orchestrates: every task starts a command in
its own Python environment (`python -m extract`, `python -m load`, `dbt`) and keeps the
command's JSON result. No data work runs inside Airflow.

1. **start_run** writes this run to `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` as RUNNING.
2. One group per source and one group per table in `config/sources.yml`, each with:
   - **extract**: dlt brings that one table into the S3 landing bucket. The tables of a
     source share one dlt state file, so a pool with one slot per source runs them one at
     a time, while different sources run side by side.
   - **new_rows** (branch): goes to **load** if the extract landed rows (or the table
     lands a full copy every run), else to **nothing_new**.
   - **load**: COPY INTO loads that table's new files into bronze.
3. **check_freshness** runs `dbt source freshness`. A full-copy source older than 50 hours
   fails the run before dbt builds gold on stale data.
4. **dbt** (Cosmos): one `dbt build` of silver and gold, with an Airflow task per model and
   per test so I can see and retry each one.
5. **finish_run** (teardown, runs even after a failure) writes the final status, rows and
   failed tasks to the audit row and posts the run summary to Slack.

Every task retries twice (2, then 4 minutes). Any task that fails after its retries posts
an alert to Slack with its error and log link. Every step can run again safely: dlt only
brings what's new, COPY never loads a file twice, and the gold facts merge on
`_changed_at`, so a second run on the same day leaves gold as it was.

If a load fails and its next extract finds nothing new, the files from the failed run wait
in S3: clearing that load task (or running `python -m load run <source>`) picks them up.

Failure drills (each one breaks a single thing on purpose, where it would really break):
- `{"fail_extract_of": "sheets.marketing_campaigns_promos"}` fails that extract at once.
- `{"drill": "bad_credential"}`: the bootcamp_s3.app_events extract signs in with a broken
  secret key, S3 rejects it, the task retries twice and then alerts.
- `{"drill": "stale_data"}`: every load is skipped and the freshness limits drop to one
  minute, so **check_freshness** fails and dbt never builds gold on stale data.
- `{"drill": "failing_test"}`: a dbt test on silver refunds fails, dbt skips the gold
  models built from it, and the test task alerts.
`bash scripts/run-failure-drills.sh` runs them all against the production host.
"""

from __future__ import annotations

import os
from datetime import UTC, datetime, timedelta
from typing import Any

import pendulum
from airflow.providers.standard.operators.empty import EmptyOperator
from airflow.sdk import Param, TaskGroup, dag, get_current_context, setup, task, teardown
from airflow.sdk.exceptions import AirflowFailException
from airflow.timetables.trigger import CronTriggerTimetable
from cosmos import DbtTaskGroup, ExecutionConfig, ProfileConfig, ProjectConfig, RenderConfig
from cosmos.constants import ExecutionMode, InvocationMode, LoadMode, TestBehavior

from orchestration import runner

DAG_ID = "cdebite_daily"
TIMEZONE = "Europe/Lisbon"
DBT_DIR = runner.dbt_project_dir()
# dev on my laptop (my own schemas), prod on the Airflow host.
DBT_TARGET = os.environ.get("DBT_TARGET", "prod")
# Read at parse time, so the graph shows every table. A new table shows up as soon as the
# dag-processor reads the file again (every few minutes).
SOURCES = runner.registry_tables()
TABLES = [f"{s}.{t.name}" for s, tables in SOURCES.items() for t in tables]


def pool_for(source: str) -> str:
    """One slot per source (docker/pools.json): its tables share one dlt state file."""
    return f"dlt_{source}"


@dag(
    dag_id=DAG_ID,
    schedule=CronTriggerTimetable("0 2 * * *", timezone=TIMEZONE),
    start_date=pendulum.datetime(2026, 12, 1, tz=TIMEZONE),
    catchup=False,
    max_active_runs=1,  # two runs at once would race on the same landing state and facts
    dagrun_timeout=timedelta(hours=3),
    default_args={
        "owner": "cdebite",
        "retries": 2,
        "retry_delay": timedelta(minutes=2),
        "retry_exponential_backoff": True,  # 2, then 4 minutes
        "max_retry_delay": timedelta(minutes=15),
        "execution_timeout": timedelta(minutes=60),
        "on_failure_callback": runner.on_task_failure,
    },
    params={
        "fail_extract_of": Param(
            "",
            type="string",
            enum=["", *TABLES],
            description="Drill: fail this table's extract on purpose to test the alerts.",
        ),
        "drill": Param(
            "",
            type="string",
            enum=["", *runner.DRILLS],
            description="Failure drill: break one thing on purpose (see the DAG docs).",
        ),
    },
    tags=["cdebite", "daily"],
    doc_md=__doc__,
)
def cdebite_daily() -> None:
    @setup
    @task
    def start_run() -> str:
        context = get_current_context()
        dag_run = context["dag_run"]
        started_at = getattr(dag_run, "start_date", None) or datetime.now(UTC)
        logical_date = getattr(dag_run, "logical_date", None)
        runner.run_pipeline(
            ["-m", "orchestration", "audit-start"],
            stdin={
                "run_id": dag_run.run_id,
                "dag_id": dag_run.dag_id,
                "run_type": getattr(dag_run.run_type, "value", str(dag_run.run_type)),
                "logical_date": logical_date.isoformat() if logical_date else None,
                "started_at": started_at.isoformat(),
                "dbt_target": DBT_TARGET,
                "image_version": os.environ.get("CDEBITE_IMAGE_VERSION"),
            },
        )
        return started_at.isoformat()

    @task(execution_timeout=timedelta(minutes=45))
    def extract(source: str, table: str) -> dict[str, Any]:
        context = get_current_context()
        if context["params"].get("fail_extract_of") == f"{source}.{table}":
            # Fails at once, no retries: the drill is about the alert, not the wait.
            raise AirflowFailException(f"forced failure drill on the {source}.{table} extract")
        drill = context["params"].get("drill") or ""
        if runner.DRILL_TABLES.get(drill) != f"{source}.{table}":
            drill = ""
        return runner.extract_table(source, table, drill)

    @task.branch
    def new_rows(extracted: dict[str, Any], source: str, table: str, full_copy: bool) -> str:
        rows = runner.landed_rows(extracted)
        print(f"{source}.{table}: {rows} rows landed (full copy: {full_copy})")
        if get_current_context()["params"].get("drill") == "stale_data":
            print("stale data drill: skipping the load, as if it had stopped delivering")
            return f"{source}.{table}.nothing_new"
        if rows > 0 or full_copy:
            return f"{source}.{table}.load"
        return f"{source}.{table}.nothing_new"

    @task(execution_timeout=timedelta(minutes=30))
    def load(source: str, table: str) -> dict[str, Any]:
        run_id = get_current_context()["run_id"]
        return {"source": source, "table": table, **runner.load_table(source, table, run_id)}

    @task(retries=1, execution_timeout=timedelta(minutes=15), trigger_rule="none_failed")
    def check_freshness() -> dict[str, Any]:
        return runner.check_freshness(get_current_context()["params"].get("drill") or "")

    started = start_run()
    freshness = check_freshness()
    extract_ids: list[str] = []
    load_ids: list[str] = []

    for source, tables in SOURCES.items():
        with TaskGroup(group_id=source, tooltip=f"{source}: extract and load each table"):
            for spec in tables:
                with TaskGroup(group_id=spec.name):
                    extracted = extract.override(task_id="extract", pool=pool_for(source))(
                        source, spec.name
                    )
                    branch = new_rows.override(task_id="new_rows")(
                        extracted, source, spec.name, spec.full_copy
                    )
                    loaded = load.override(task_id="load")(source, spec.name)
                    skipped = EmptyOperator(task_id="nothing_new")
                    started >> extracted
                    branch >> [loaded, skipped]
                    [loaded, skipped] >> freshness
                    extract_ids.append(f"{source}.{spec.name}.extract")
                    load_ids.append(f"{source}.{spec.name}.load")

    dbt = DbtTaskGroup(
        group_id="dbt",
        project_config=ProjectConfig(
            dbt_project_path=DBT_DIR,
            manifest_path=DBT_DIR / "target" / "manifest.json",
            install_dbt_deps=False,  # packages are baked into the image at build time
        ),
        profile_config=ProfileConfig(
            profile_name="cde_bite",
            target_name=DBT_TARGET,
            profiles_yml_filepath=DBT_DIR / "profiles.yml",
        ),
        execution_config=ExecutionConfig(
            # One `dbt build` for the whole project (the producer task). Each model and test
            # task watches that build's results instead of starting dbt again, so dbt and
            # Elementary's on-run-end hooks run once per run, not once per model.
            execution_mode=ExecutionMode.WATCHER,
            invocation_mode=InvocationMode.SUBPROCESS,
            dbt_executable_path=runner.dbt_executable(),
            # A retry of the producer would be skipped by Cosmos anyway: failed models retry
            # one by one in their own task instead.
            setup_operator_args={"retries": 0, "execution_timeout": timedelta(minutes=90)},
        ),
        render_config=RenderConfig(
            load_method=LoadMode.DBT_MANIFEST,
            test_behavior=TestBehavior.AFTER_EACH,
        ),
        operator_args={
            "install_deps": False,
            "retries": 1,
            # Empty in every normal run; the failing_test drill turns on one silver test.
            "vars": {"cdebite_drill": "{{ params.drill }}"},
        },
    )

    @teardown
    @task(retries=2)
    def finish_run(started_at: str) -> dict[str, Any]:
        context = get_current_context()
        ti, dag_run = context["ti"], context["dag_run"]
        states = ti.get_task_states(dag_id=dag_run.dag_id, run_ids=[dag_run.run_id])
        return runner.run_pipeline(
            ["-m", "orchestration", "audit-finish"],
            stdin={
                "run_id": dag_run.run_id,
                "dag_id": dag_run.dag_id,
                "started_at": started_at,
                "finished_at": datetime.now(UTC).isoformat(),
                "task_states": states.get(dag_run.run_id, {}),
                "extracts": _pulled(ti, extract_ids),
                "loads": _pulled(ti, load_ids),
                "freshness": ti.xcom_pull(task_ids="check_freshness", default=None),
                "dbt_target": DBT_TARGET,
                "image_version": os.environ.get("CDEBITE_IMAGE_VERSION"),
                "skip_tasks": [ti.task_id],
            },
        )

    freshness >> dbt >> finish_run(started)


def _pulled(ti: Any, task_ids: list[str]) -> list[dict[str, Any]]:
    """The results of these tasks; a task that failed or was skipped simply has none."""
    pulled = ti.xcom_pull(task_ids=task_ids, default=None)
    if pulled is None:
        return []
    if isinstance(pulled, dict):
        return [pulled]
    return [p for p in pulled if isinstance(p, dict)]


cdebite_daily()
