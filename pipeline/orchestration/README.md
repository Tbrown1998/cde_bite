# orchestration

**In one sentence:** The small Python package that sits between Airflow and my pipeline: it starts each piece of work as a separate program, writes one audit row per run and posts Slack alerts.

<p align="center"><img src="../../docs/diagrams/gif/task_runner.gif" alt="How one Airflow task runs a piece of the pipeline" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/task_runner.png) · Source: [task_runner.mmd](../../docs/diagrams/src/task_runner.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Grey box: Airflow's own Python, which holds only Airflow and Cosmos.
- Orange box: the pipeline's Python (`/opt/pipeline-venv`), with dlt, the Snowflake connector, boto3 and my code.
- Teal box: dbt's own Python (`/opt/dbt-venv`).
- Moving blue arrows: a task starting a program and getting its result back. The dashed arrow is what happens when the program fails.

## Why it exists

Airflow only orchestrates. It decides what runs, in what order, with which retries, but it never does the data work itself. If dlt, dbt and the Snowflake connector were installed into Airflow's Python, their library versions would fight Airflow's own (Airflow pins hundreds of them), and an upgrade of one would break the other.

So every data task runs as its own program, from its own environment, and talks back with one line of JSON. This folder holds the glue for that, and nothing else.

## What's here

| File | Runs in | What it does |
|---|---|---|
| `runner.py` | Airflow's Python | Reads `pipeline/sources.yml` to list the tables, builds each command (`python -m pipeline.extract run ...`, `python -m pipeline.load run ...`), starts it, and turns the last line of its output into the task's result. A non-zero exit fails the task with the end of the error text. Also holds `on_task_failure`, the callback that sends the Slack alert. Uses only the standard library and PyYAML |
| `run_audit.py` | Pipeline's Python | One row per run in `CDEBITE_RAW.AUDIT.PIPELINE_RUNS`: written as `RUNNING` by the first task, finished by the last one with the status, the failed tasks, and rows extracted and loaded per source. Both writes are a `MERGE` on `RUN_ID`, so a retried task updates the same row |
| `alerts.py` | Pipeline's Python | Slack messages: one per failed task (after its retries) and one summary per run. The webhook URL is read from SSM (`slack/alerts_webhook_url`) when a message is sent, never stored. A Slack problem is logged and never fails the pipeline |
| `__main__.py` | Pipeline's Python | The command line Airflow calls: `audit-start`, `audit-finish`, `alert-task`. Each reads JSON on stdin and prints one JSON line |

## How a run uses it

1. `start_run` calls `python -m pipeline.orchestration audit-start`: a `RUNNING` row appears in `PIPELINE_RUNS`.
2. Each `extract` and `load` task calls `runner.py`, which starts `python -m pipeline.extract` or `python -m pipeline.load` for one table.
3. If a task still fails after its 2 retries, `on_task_failure` calls `python -m pipeline.orchestration alert-task`: a red Slack message with the task, the attempt, the error and a link to the log.
4. `finish_run` (a teardown task, so it runs even after a failure) calls `audit-finish`: the row gets its final status and Slack gets the run summary.

## Try it

```bash
uv run pytest tests/orchestration -q                       # the runner, the audit and the Slack text, no cloud needed
echo '{"dag_id":"x","task_id":"y","run_id":"z","try_number":1,"error":"test","log_url":null,"map_label":null}' \
  | uv run python -m pipeline.orchestration alert-task               # a real Slack message (needs aws sso login)
```

In Snowflake, the latest runs:

```sql
select run_id, status, failed_tasks, started_at, finished_at
from CDEBITE_RAW.AUDIT.PIPELINE_RUNS
order by started_at desc
limit 10;
```

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Imported by | [airflow/dags](../../airflow/README.md) | `runner.py` only |
| Reads | [pipeline/sources.yml](../sources.md) | The list of tables |
| Starts | [pipeline/extract/](../extract/README.md), [pipeline/load/](../load/README.md) | One program per table |
| Writes | Snowflake `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` | One row per run, as `LOADER` |
| Posts to | Slack | Task alerts and run summaries |
| Tested by | [tests/orchestration](../../tests/README.md) | Every function, without Airflow, Snowflake or Slack |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Task fails with `the command printed no JSON result` | The program crashed before printing its result | The task log shows the end of stderr | Fix the error shown there, usually in `pipeline/extract/` or `pipeline/load/` |
| Task fails with `exited with 1` | The program itself failed | Same log | Read the error; run the same command by hand with `scripts/airflow-local.sh airflow ...` |
| No Slack messages, pipeline fine | Webhook secret missing or wrong | `aws ssm get-parameter --name /cdebite/shared/slack/alerts_webhook_url --with-decryption` exists | Re-save `slack/alerts_webhook_url` in SSM |
| A run stays `RUNNING` in `PIPELINE_RUNS` | `finish_run` never ran (the server stopped mid-run) | Airflow UI: the run's last task | Clear `finish_run` for that run, or let the next run start fresh |
| `ModuleNotFoundError` for dlt or snowflake in an Airflow log | Something imported the pipeline's code into Airflow's Python | `bash .github/scripts/check-image.sh <image>` | Import only `pipeline.orchestration.runner` in the DAG |
