# Airflow

**In one sentence:** One DAG runs my whole pipeline every night at 02:00 Lisbon: an extract, branch and load per table, a freshness check, then dbt, with retries, Slack alerts and a run record.

<p align="center"><img src="../docs/diagrams/gif/daily_dag.gif" alt="The cdebite_daily DAG, grouped" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/daily_dag.png) · Source: [daily_dag.mmd](../docs/diagrams/src/daily_dag.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

<p align="center"><img src="../docs/diagrams/gif/retries_and_alerts.gif" alt="What happens when a task fails" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/retries_and_alerts.png) · Source: [retries_and_alerts.mmd](../docs/diagrams/src/retries_and_alerts.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- First picture: the shape of one run. Each orange group is one source; its tables run one at a time (one pool slot), the three sources run side by side.
- Second: a failed task retries first; only then does Slack hear about it. `finish_run` always runs and always posts the summary.

One DAG, [`dags/cdebite_daily.py`](dags/cdebite_daily.py), runs my whole pipeline every day at
02:00 Lisbon time. It runs in my Docker image (see [docker/](../docker/README.md)).

Airflow only orchestrates. Each task starts a command in its own Python environment and keeps the
command's JSON result: `python -m extract`, `python -m load` and `python -m orchestration` from
`/opt/pipeline-venv`, and `dbt` from `/opt/dbt-venv`. Airflow's own Python has only Airflow and
Cosmos, so the DAG file says what runs, in what order and with which retries, and nothing else.
[`orchestration/runner.py`](../orchestration/runner.py) is the small bridge that starts the
commands.

```text
start_run (setup)
   ├─ supabase                        one group per source in config/sources.yml
   │    ├─ users                      one group per table
   │    │    extract -> new_rows ─┬─> load          (COPY INTO -> CDEBITE_RAW.BRONZE)
   │    │                         └─> nothing_new   (no new rows: skip the load)
   │    ├─ restaurants ... couriers   (6 tables, one at a time: pool dlt_supabase)
   ├─ bootcamp_s3  (2 tables, pool dlt_bootcamp_s3)
   └─ sheets       (4 tables, pool dlt_sheets)
        └─ check_freshness (dbt source freshness)
             └─ dbt  (Cosmos: one dbt build, a task per model and per test)
                  └─ finish_run (teardown: runs even after a failure)
```

## What each task does

| Task | What it does | If it fails |
|---|---|---|
| `start_run` | Writes the run to `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` as RUNNING | Nothing else runs (no Snowflake means no pipeline) |
| `<source>.<table>.extract` | dlt pulls one table into the landing bucket | Retries twice, 2 then 4 minutes apart; only that table's load waits |
| `<source>.<table>.new_rows` | Branch: `load` if the extract landed rows or the table lands a full copy every run, else `nothing_new` | |
| `<source>.<table>.load` | COPY INTO loads that table's new landing files into bronze and records each file in `AUDIT.FILE_LOADS` | Retries twice; a file COPY can't read is skipped and reported, not fatal |
| `<source>.<table>.nothing_new` | Marks that the table had nothing new, so the graph shows why the load didn't run | |
| `check_freshness` | `dbt source freshness` on the full-copy sources (couriers, the four sheets): warn after 26 h, error after 50 h. Runs when every load either succeeded or was skipped by its branch | Gold isn't built on stale data |
| `dbt.*` | Cosmos runs one `dbt build` (the `dbt_producer_watcher` task) and each model and test task follows its own result | A failed model or test retries once on its own |
| `finish_run` | Writes the final status, failed tasks, rows and freshness to the audit row and posts the run summary to Slack | Doesn't change the run's state (teardown) |

A run triggered with the `drill` param (`bad_credential`, `stale_data` or `failing_test`)
breaks one thing on purpose to prove the table above; `fail_extract_of` fails one extract at
once. Normal runs leave both empty. The drills and what each must show are in
[docs/operations.md](../docs/operations.md#failure-drills).

## Choices

- **Airflow only orchestrates.** dlt, the Snowflake connector and dbt never load inside Airflow's
  Python. A task is a command with arguments, a JSON result, retries and a timeout. I can upgrade
  dlt or the connector without waiting for Airflow's constraints, and run any task by hand with
  the same command.
- **A task per table.** A failed table retries on its own and its alert names the table, while the
  other tables carry on. Adding a table or a source to `config/sources.yml` adds its tasks the
  next time the DAG file is parsed, with no DAG change.
- **A pool per source, one slot each.** The tables of a source share one dlt pipeline and its state
  file, so two of them extracting at once could overwrite each other's state. The pool runs a
  source's tables one at a time while the three sources run side by side. Pools live in
  [docker/pools.json](../docker/pools.json) and are created every time Compose starts.
- **Branch on new rows.** A table whose extract landed nothing skips its load. Full-copy tables
  (couriers, the four sheets) always load. If a load fails and the next extract finds nothing new,
  that run's files wait in S3: clearing the load task picks them up.
- **Cosmos in watcher mode.** dbt runs once per run instead of once per model, so dbt's startup and
  Elementary's on-run-end hooks happen once, and I still get a task per model and per test to read
  and retry. Cosmos calls `/opt/dbt-venv/bin/dbt` as a separate process and reads its JSON log. The
  task graph comes from the dbt manifest baked into the image, so the scheduler never runs dbt just
  to draw the DAG.
- **Setup and teardown.** `finish_run` is a teardown task: it runs whatever happened upstream, and
  its own result doesn't decide the run's state. Clearing any task re-runs `start_run` and
  `finish_run` with it, so the audit row stays right.
- **Alerts.** Every task has `on_failure_callback` (once its retries are used up): a Slack message
  with the task, the error and a link to its log. `finish_run` posts one summary per run, green or
  red. The webhook URL is read from SSM when a message is sent. Posting never fails a task.
- **Safe to run again.** dlt only extracts what's new (its state is in landing), COPY never loads a
  file twice, and the gold facts merge on `_changed_at`. A second run on the same day leaves every
  gold table as it was (`scripts/check-airflow-dag.sh --full` proves it).
- **One run at a time, no catchup.** Two runs at once would race on dlt's state and the facts. A
  missed day isn't replayed on its own: the next run picks up everything since the last one.

## Running it on my laptop

```bash
aws sso login
bash scripts/airflow-local.sh up          # build, start, wait until healthy
bash scripts/airflow-local.sh password    # admin password for http://localhost:8080
bash scripts/airflow-local.sh airflow dags unpause cdebite_daily   # a paused DAG never starts a run, even a manual one
bash scripts/airflow-local.sh airflow dags trigger cdebite_daily
```

Checks, smallest first:

```bash
bash scripts/check-airflow-dag.sh            # quick: image, containers, DAG shape (a few minutes)
bash scripts/check-airflow-dag.sh --smoke    # + one sheet extracted and loaded, dbt signs in (about 2 more)
bash scripts/check-airflow-dag.sh --full     # + two full runs and a failure drill (45 to 60 more)
```

Any single task can also run by hand inside the stack, with the same command Airflow uses:

```bash
bash scripts/airflow-local.sh compose exec -w /opt/cde_bite airflow-scheduler \
  /opt/pipeline-venv/bin/python -m extract run sheets --tables marketing_campaigns_promos --json
```

On my laptop the DAG starts paused and `DBT_TARGET=dev` builds my own dev schemas. On the EC2
host it starts unpaused and builds `prod` (see [infra/host](../infra/host/README.md)). AWS credentials come from my SSO session and expire with it: after `aws sso login`, run
`bash scripts/airflow-local.sh refresh-aws`.

Failure drill: trigger with `{"fail_extract_of": "sheets.marketing_campaigns_promos"}`. That one
extract fails at once (no retries), the other tables still load, dbt never starts, Slack gets the
alert and the red summary, and the audit row says FAILED with that one task.

## Docs

- Airflow setup and teardown tasks: https://airflow.apache.org/docs/apache-airflow/stable/howto/setup-and-teardown.html
- Branching: https://airflow.apache.org/docs/apache-airflow/stable/core-concepts/dags.html#branching
- Pools: https://airflow.apache.org/docs/apache-airflow/stable/administration-and-deployment/pools.html
- Cosmos watcher mode: https://astronomer.github.io/astronomer-cosmos/guides/run_dbt/airflow-worker/watcher-execution-mode.html
- dbt source freshness: https://docs.getdbt.com/reference/resource-properties/freshness

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [config/sources.yml](../config/README.md) | Which task groups and tasks to draw |
| Runs | [orchestration/runner.py](../orchestration/README.md) | Every task's command, in its own environment |
| Runs | [extract/](../extract/README.md), [load/](../load/README.md), [dbt/](../dbt/README.md) | The pipeline's steps |
| Writes | `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` | One row per run |
| Alerts | Slack `#cdebite-alerts` | Failed tasks, run summaries |
| Runs inside | [docker/](../docker/README.md) | The image, on my laptop or [the server](../infra/host/README.md) |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| No run at 02:00 | DAG paused, or the server isn't running | `bash scripts/airflow-host.sh airflow dags list`; `status` | Unpause; switch the runtime on |
| A manual trigger never starts | A paused DAG never starts runs, even manual ones | DAG toggle in the UI | Unpause it |
| Tasks stuck in queued | Pool full, or the scheduler is down | Pools page; `airflow-local.sh logs airflow-scheduler` | Wait for the slot, or restart with `airflow-local.sh up` |
| Load skipped though files exist | An earlier load failed and the next extract found nothing new | `AUDIT.FILE_LOADS`, landing folder | Clear that table's load task |
| `check_freshness` red | A full-copy source didn't load today | Its log names the tables | Fix the load, clear it, then clear freshness |
| No Slack messages | Webhook URL wrong or revoked in SSM | Task log of `finish_run` | New webhook in SSM `slack/alerts_webhook_url` |
| Laptop: tasks fail with expired credentials | SSO session ended | `aws sts get-caller-identity` | `aws sso login`, then `bash scripts/airflow-local.sh refresh-aws` |
