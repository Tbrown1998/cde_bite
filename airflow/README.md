# Airflow

**In one sentence:** One DAG runs my whole pipeline every night at 02:00 Lisbon: an extract, branch and load per table, a freshness check, then dbt, with retries and Slack alerts.

<p align="center"><img src="../docs/diagrams/gif/daily_dag.gif" alt="The cdebite_daily DAG, grouped" width="100%"></p>

<p align="center"><img src="../docs/diagrams/gif/retries_and_alerts.gif" alt="What happens when a task fails" width="95%"></p>

How to read it:

- First picture: the shape of one run. Each orange group is one source; its tables run one at a time (one pool slot), the three sources run side by side.
- Second: a failed task retries first; only then does Slack hear about it. A run that gets to the end posts a green message.

One DAG, [`dags/cdebite_daily.py`](dags/cdebite_daily.py), runs my whole pipeline every day at
02:00 Lisbon time. It runs in my Docker image (see [docker/](../docker/README.md)).

Airflow only orchestrates. Each task runs one command in its own Python environment:
`python -m pipeline.extract` and `python -m pipeline.load` from `/opt/pipeline-venv`, and `dbt`
from `/opt/dbt-venv`. Airflow's own Python has only Airflow and Cosmos.

```text
supabase                              one group per source in pipeline/sources.yml
   ├─ users                           one group per table
   │    extract -> new_rows ─┬─> load          (COPY INTO -> CDEBITE_RAW.BRONZE)
   │                         └─> nothing_new   (no new rows: skip the load)
   ├─ restaurants ... couriers        (6 tables, one at a time: pool dlt_supabase)
bootcamp_s3                           (2 tables, pool dlt_bootcamp_s3)
sheets                                (4 tables, pool dlt_sheets)
   └─ check_freshness                 (dbt source freshness)
        └─ dbt                        (Cosmos: one dbt build, a task per model and per test)
             └─ report_success        (green Slack message)
```

## What each task does

| Task | What it does | If it fails |
|---|---|---|
| `<source>.<table>.extract` | dlt pulls one table into the landing bucket | Retries twice, 2 then 4 minutes apart; only that table's load waits |
| `<source>.<table>.new_rows` | Branch: `load` if the extract landed rows, else `nothing_new` | |
| `<source>.<table>.load` | COPY INTO loads that table's new landing files into bronze | Retries twice, then Slack hears about it and dbt doesn't run. The other tables still load |
| `<source>.<table>.nothing_new` | Marks that the table had nothing new, so the graph shows why the load didn't run | |
| `check_freshness` | `dbt source freshness` on the full-copy sources (couriers, the four sheets): warn after 26 h, error after 50 h. Runs when every load either succeeded or was skipped by its branch | Gold isn't built on stale data |
| `dbt.*` | Cosmos runs one `dbt build` (the `dbt_producer_watcher` task) and each model and test task follows its own result | A failed model or test retries once on its own |
| `report_success` | Posts a green message to Slack | A Slack problem is logged and never fails the run |

## The DAG file, top to bottom

[`dags/cdebite_daily.py`](dags/cdebite_daily.py) is about 130 lines. Airflow reads it again and again to know what the DAG looks like, so nothing at the top level is slow or signs in anywhere.

1. **Paths.** Where the image keeps the two Python environments and the dbt project.
2. **`SOURCES`.** The table list, straight from `pipeline/sources.yml`. That's how a new table gets its tasks without a change here.
3. **`tell_slack`.** What happens when a task has used up its retries.
4. **`new_rows`.** The branch: one line that looks at the extract's row count.
5. **The DAG.** Its settings (the table below), then a loop that gives every table its four tasks, then dbt, then the order they run in.

## The settings, and why

| Setting | Value | Why |
|---|---|---|
| `schedule` | `0 2 * * *`, `Europe/Lisbon` | After the day is over where the business is. It stays 02:00 when the clocks change |
| `catchup` | `False` | A missed day needs no run of its own: the next run picks up everything new |
| `max_active_runs` | `1` | Two runs would fight over dlt's bookmarks |
| `retries`, `retry_delay` | `2`, starting at 2 minutes and doubling | Most failures are a network hiccup that's gone a few minutes later |
| `execution_timeout` | 45 minutes; the dbt build 90 | A hung connection fails and retries, and doesn't sit there all night |
| `dagrun_timeout` | 3 hours | A ceiling on the whole run |
| `pool` on `extract` | `dlt_<source>`, one slot | One table of a source at a time |
| `trigger_rule` on `check_freshness` | `none_failed` | By default a skipped parent skips the task too. Every table skips one of its two branches, so freshness would never run |
| `on_failure_callback` | `tell_slack` | One Slack message per failed task, after its last retry |

## One table through one night

`supabase.orders`, on a night when some orders changed:

1. `supabase.orders.extract` waits for the one slot of `dlt_supabase`, then runs this command:

   ```text
   /opt/pipeline-venv/bin/python -m pipeline.extract supabase orders
   ```

   dlt writes a Parquet file to landing. The last line the command prints is the task's result (the number here is made up):

   ```json
   {"rows": 42}
   ```

2. `new_rows` sees 42 rows and picks `load`. `nothing_new` is skipped, and turns pink in the UI.
3. `supabase.orders.load` runs `python -m pipeline.load supabase orders`. Snowflake copies the file into `BRONZE.SUPABASE__ORDERS`.
4. When the other tables are done too, `check_freshness` passes and the dbt build starts. The tasks for `stg_supabase__orders`, `int_orders__current` and `fct_orders` turn green one after another.
5. `report_success` posts a green message to Slack.

On a night when no order changed, step 2 picks `nothing_new`, no load runs, and the rest goes on as normal.

## Choices

- **Airflow only orchestrates.** dlt, the Snowflake connector and dbt never load inside Airflow's
  Python. A task is a command with a JSON result, retries and a timeout. I can upgrade
  dlt or the connector without waiting for Airflow's constraints, and run any task by hand with
  the same command.
- **A task per table.** A failed table retries on its own and its alert names the table, while the
  other tables carry on. Adding a table or a source to `pipeline/sources.yml` adds its tasks the
  next time the DAG file is parsed, with no DAG change.
- **A pool per source, one slot each.** The tables of a source share one dlt pipeline and its state
  file, so two of them extracting at once could overwrite each other's state. The pool runs a
  source's tables one at a time while the three sources run side by side. Pools live in
  [docker/pools.json](../docker/pools.json) and are created every time Compose starts.
- **Branch on new rows.** A table whose extract landed nothing skips its load. Full-copy tables
  (couriers, the four sheets) land rows every time, so they always load. If a load fails and the next extract finds nothing new,
  that run's files wait in S3: clearing the load task picks them up.
- **Cosmos in watcher mode.** dbt runs once per run instead of once per model, so dbt's startup
  happens once, and I still get a task per model and per test to read
  and retry. Cosmos calls `/opt/dbt-venv/bin/dbt` as a separate process and reads its JSON log. The
  task graph comes from the dbt manifest baked into the image, so the scheduler never runs dbt just
  to draw the DAG.
- **Alerts.** Every task has `on_failure_callback` (once its retries are used up): a red Slack
  message with the task and a link to its log. The last task posts a green one. The webhook URL is
  read from SSM when a message is sent. Posting never fails a task.
- **Safe to run again.** dlt only extracts what's new (its state is in landing), COPY never loads a
  file twice, and dbt rebuilds its tables from bronze. A second run on the same day leaves every
  gold table as it was.
- **One run at a time, no catchup.** Two runs at once would race on dlt's state. A
  missed day isn't replayed on its own: the next run picks up everything since the last one.

## Running it on my laptop

```bash
aws sso login
bash scripts/airflow-local.sh up          # build, start, wait until healthy
bash scripts/airflow-local.sh password    # admin password for http://localhost:8080
bash scripts/airflow-local.sh airflow dags unpause cdebite_daily   # a paused DAG never starts a run, even a manual one
bash scripts/airflow-local.sh airflow dags trigger cdebite_daily
```

To check the image the same way CI does (Airflow version, the three environments, the DAG
parses with a task per table and per dbt node):

```bash
docker compose -f docker/compose.yaml build
bash .github/scripts/check-image.sh cdebite-airflow:local
```

Any single task can also run by hand inside the stack, with the same command Airflow uses:

```bash
bash scripts/airflow-local.sh compose exec -w /opt/cde_bite airflow-scheduler \
  /opt/pipeline-venv/bin/python -m pipeline.extract sheets marketing_campaigns_promos
```

On my laptop the DAG starts paused and `DBT_TARGET=dev` builds my own dev schemas. On the EC2
host it starts unpaused and builds `prod` (see [infra/modules/host](../infra/modules/host/README.md)). AWS credentials come from my SSO session and expire with it: after `aws sso login`, run
`bash scripts/airflow-local.sh refresh-aws`.

To see an alert without breaking anything, post one by hand:

```bash
bash scripts/airflow-local.sh compose exec -w /opt/cde_bite airflow-scheduler \
  /opt/pipeline-venv/bin/python -m pipeline.slack "hello from my laptop"
```

## Docs

- BashOperator: https://airflow.apache.org/docs/apache-airflow-providers-standard/stable/operators/bash.html
- Branching: https://airflow.apache.org/docs/apache-airflow/stable/core-concepts/dags.html#branching
- Pools: https://airflow.apache.org/docs/apache-airflow/stable/administration-and-deployment/pools.html
- Cosmos watcher mode: https://astronomer.github.io/astronomer-cosmos/guides/run_dbt/airflow-worker/watcher-execution-mode.html
- dbt source freshness: https://docs.getdbt.com/reference/resource-properties/freshness

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [pipeline/sources.yml](../pipeline/README.md) | Which task groups and tasks to draw |
| Runs | [pipeline/extract/](../pipeline/extract/README.md), [load.py](../pipeline/README.md#loadpy), [dbt/](../dbt/README.md) | The pipeline's steps |
| Alerts | Slack `#cdebite-alerts` | Failed tasks, finished runs |
| Runs inside | [docker/](../docker/README.md) | The image, on my laptop or [the server](../infra/modules/host/README.md) |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| No run at 02:00 | DAG paused, or the server isn't running | `bash scripts/airflow-host.sh airflow dags list`; `status` | Unpause; switch the runtime on |
| A manual trigger never starts | A paused DAG never starts runs, even manual ones | DAG toggle in the UI | Unpause it |
| Tasks stuck in queued | Pool full, or the scheduler is down | Pools page; `airflow-local.sh logs airflow-scheduler` | Wait for the slot, or restart with `airflow-local.sh up` |
| Load skipped though files exist | An earlier load failed and the next extract found nothing new | The earlier run's red load task | Clear that table's load task |
| `check_freshness` red | A full-copy source didn't load today | Its log names the tables | Fix the load, clear it, then clear freshness |
| No Slack messages | Webhook URL wrong or revoked in SSM | The log of `report_success` says `Slack message not sent` | New webhook in SSM `slack/alerts_webhook_url` |
| Laptop: tasks fail with expired credentials | SSO session ended | `aws sts get-caller-identity` | `aws sso login`, then `bash scripts/airflow-local.sh refresh-aws` |
