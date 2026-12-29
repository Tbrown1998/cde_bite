"""
### CDEBite daily pipeline

Every day at 02:00 Lisbon time. Airflow only starts commands, in this order:

1. For each table in `pipeline/sources.yml`: **extract** what's new to S3, then **load** it into
   Snowflake bronze. With no new rows the load is skipped.
2. **check_freshness**: stop here if a source has gone stale.
3. **dbt**: build and test silver and gold.
4. **report_success**: a green Slack message. Any failed task sends a red one.

Every step is safe to run again.
"""

import json
import os
import subprocess
from datetime import timedelta
from pathlib import Path

import pendulum
import yaml
from airflow.providers.standard.operators.bash import BashOperator
from airflow.providers.standard.operators.empty import EmptyOperator
from airflow.sdk import TaskGroup, dag, task
from airflow.timetables.trigger import CronTriggerTimetable
from cosmos import DbtTaskGroup, ExecutionConfig, ProfileConfig, ProjectConfig, RenderConfig
from cosmos.constants import ExecutionMode, InvocationMode, LoadMode, TestBehavior

# Set in docker/Dockerfile. The pipeline and dbt each have their own Python environment.
HOME = Path(os.environ["CDEBITE_HOME"])
PYTHON = f"{os.environ['PIPELINE_VENV']}/bin/python"
DBT = f"{os.environ['DBT_VENV']}/bin/dbt"
DBT_PROJECT = HOME / "dbt"

SOURCES = yaml.safe_load((HOME / "pipeline/sources.yml").read_text())["sources"]


def tell_slack(context) -> None:
    ti = context["ti"]
    text = f":red_circle: *{ti.task_id}* failed in `{ti.run_id}`\n<{ti.log_url}|Open the log>"
    subprocess.run([PYTHON, "-m", "pipeline.slack", text], cwd=HOME, check=False)  # noqa: S603


@task.branch
def new_rows(extracted: dict, table_group: str) -> str:
    return f"{table_group}.load" if extracted["rows"] else f"{table_group}.nothing_new"


@dag(
    schedule=CronTriggerTimetable("0 2 * * *", timezone="Europe/Lisbon"),
    start_date=pendulum.datetime(2026, 12, 1, tz="Europe/Lisbon"),
    catchup=False,
    max_active_runs=1,  # two runs at once would fight over dlt's bookmarks
    dagrun_timeout=timedelta(hours=3),
    default_args={
        "retries": 2,
        "retry_delay": timedelta(minutes=2),
        "retry_exponential_backoff": True,
        "execution_timeout": timedelta(minutes=45),
        "on_failure_callback": tell_slack,
    },
    tags=["cdebite", "daily"],
    doc_md=__doc__,
)
def cdebite_daily():
    check_freshness = BashOperator(
        task_id="check_freshness",
        # Its own target folder, because Cosmos reads the one in the project.
        bash_command=f"{DBT} source freshness --target-path /tmp/freshness",
        cwd=str(DBT_PROJECT),
        trigger_rule="none_failed",  # a skipped load is fine, a failed one isn't
    )

    for source in SOURCES:
        with TaskGroup(source["name"]):
            for table in source["tables"]:
                name = f"{source['name']} {table['name']}"
                with TaskGroup(table["name"]) as group:
                    # Each command prints its result as JSON, which becomes the task's output.
                    extract = BashOperator(
                        task_id="extract",
                        bash_command=f"{PYTHON} -m pipeline.extract {name}",
                        cwd=str(HOME),
                        output_processor=json.loads,
                        pool=f"dlt_{source['name']}",  # one at a time: they share a bookmark file
                    )
                    load = BashOperator(
                        task_id="load",
                        bash_command=f"{PYTHON} -m pipeline.load {name}",
                        cwd=str(HOME),
                        output_processor=json.loads,
                    )
                    nothing_new = EmptyOperator(task_id="nothing_new")
                    new_rows(extract.output, group.group_id) >> [load, nothing_new]
                    [load, nothing_new] >> check_freshness

    dbt = DbtTaskGroup(
        group_id="dbt",
        project_config=ProjectConfig(
            dbt_project_path=DBT_PROJECT,
            manifest_path=DBT_PROJECT / "target/manifest.json",  # made when the image is built
            install_dbt_deps=False,
        ),
        profile_config=ProfileConfig(
            profile_name="cde_bite",
            target_name=os.environ.get("DBT_TARGET", "prod"),
            profiles_yml_filepath=DBT_PROJECT / "profiles.yml",
        ),
        execution_config=ExecutionConfig(
            # One `dbt build` does the work, and a task per model and test shows its result.
            execution_mode=ExecutionMode.WATCHER,
            invocation_mode=InvocationMode.SUBPROCESS,
            dbt_executable_path=DBT,
            setup_operator_args={"retries": 0, "execution_timeout": timedelta(minutes=90)},
        ),
        render_config=RenderConfig(
            load_method=LoadMode.DBT_MANIFEST, test_behavior=TestBehavior.AFTER_EACH
        ),
        operator_args={"install_deps": False, "retries": 1},
    )

    report_success = BashOperator(
        task_id="report_success",
        bash_command=f'{PYTHON} -m pipeline.slack "$TEXT"',
        env={"TEXT": ":large_green_circle: *cdebite_daily* finished: `{{ run_id }}`"},
        append_env=True,
        cwd=str(HOME),
    )

    check_freshness >> dbt >> report_success


cdebite_daily()
