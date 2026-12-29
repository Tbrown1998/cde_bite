# orchestration

**In one sentence:** The small Python package that sits between Airflow and my pipeline: it starts each piece of work as a separate program, writes one audit row per run and posts Slack alerts.

<p align="center"><img src="../../docs/diagrams/gif/task_runner.gif" alt="How one Airflow task runs a piece of the pipeline" width="85%"></p>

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

## How `runner.py` runs a command

Every extract and load goes through one function, `run_pipeline`:

1. It builds the command with the full path to the other Python: `/opt/pipeline-venv/bin/python -m pipeline.extract run supabase --tables orders --json`.
2. It starts it as a separate process and waits. If the command needs input, it gets it as JSON on stdin, so nothing long or private ends up in the process list.
3. Whatever the program wrote to stderr goes into the Airflow log, the last 3,000 characters of it.
4. If the exit code isn't 0, it raises an error with the end of stderr. Airflow marks the task failed, and retries.
5. If it's 0, it takes the last line of stdout that's a JSON object. Libraries sometimes print things of their own, so it looks from the bottom up.

That JSON is the task's result. `new_rows` reads the row count from it, and `finish_run` adds all of them up.

`check_freshness` is the one that differs. It starts dbt, and reads the answer from the file dbt writes (`sources.json`), in a temporary folder so it can't disturb the main dbt build.

## What a run leaves behind

One row in `CDEBITE_RAW.AUDIT.PIPELINE_RUNS`:

| Column | What it tells me |
|---|---|
| `RUN_ID`, `RUN_TYPE`, `LOGICAL_DATE` | Which run, whether the schedule or I started it, and for which day |
| `STATUS` | `RUNNING`, `SUCCESS` or `FAILED` |
| `STARTED_AT`, `FINISHED_AT`, `DURATION_SECONDS` | How long it took |
| `FAILED_TASKS` | The tasks that broke. The ones that never got to run because of them are left out, so the cause stands out |
| `ROWS_EXTRACTED`, `FILES_LOADED`, `ROWS_LOADED`, `FILES_SKIPPED` | Totals over all sources |
| `SOURCES` | The same per source, with dlt's load IDs |
| `FRESHNESS` | What `check_freshness` found for each table |
| `DBT_TARGET`, `IMAGE_VERSION` | Where it built, and which release ran |

`RUN_ID` is also in `FILE_LOADS`, so I can go from a run to every file it loaded.

A run counts as `FAILED` if any task failed, or never ran because one before it failed. A skipped branch doesn't count.

## What Slack says

A failed task looks like this (the example is the failure drill):

```text
:red_circle: *cdebite_daily* failed at *sheets.marketing_campaigns_promos.extract*
Run `manual__2026-12-13T10:00:00+00:00`, attempt 1
> forced failure drill on the sheets.marketing_campaigns_promos extract
Open the log
```

The summary at the end of every run has the status and how long it took, the rows extracted and loaded, then only what needs a look: failed tasks, how many didn't run, skipped files, stale sources.

If Slack is down, the message goes to the task log and the pipeline carries on. `CDEBITE_SLACK_ALERTS=off` in `.env` does the same on purpose.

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
