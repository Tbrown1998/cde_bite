# Operating my pipeline: alerts, drills and recovery

How my production pipeline tells me something broke, how I prove that it does, and what I
do about each kind of failure. Production is the private EC2 host in
[infra/host](../infra/host/README.md), running the `cdebite_daily` DAG
([airflow/README.md](../airflow/README.md)).

## What tells me something is wrong

<p align="center"><img src="diagrams/gif/retries_and_alerts.gif" alt="What happens when a task fails" width="100%"></p>

<sub>Still picture: [PNG](diagrams/png/retries_and_alerts.png) · Source: [retries_and_alerts.mmd](diagrams/src/retries_and_alerts.mmd) · [How to read my diagrams](diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- A failed task retries first (2 more tries, 2 then 4 minutes apart). Only when its retries run out does Slack get a red message.
- Green arrows: what reaches Slack. The run summary always goes out, green or red.

| Signal | Where it shows | Sent by |
|---|---|---|
| A task failed after its retries | Slack `#cdebite-alerts`: task, run, error, log link | The task's `on_failure_callback` (`python -m orchestration alert-task`) |
| A run finished | Slack: green or red summary, rows, files, failed tasks | `finish_run` (teardown, runs even after a failure) |
| Every run, kept | `CDEBITE_RAW.AUDIT.PIPELINE_RUNS`, per file `AUDIT.FILE_LOADS` | `start_run` / `finish_run`, the bronze loader |
| A dbt test found bad rows | The failing rows in `CDEBITE_PROD.TEST_FAILURES.<test>` | dbt `store_failures` |
| The host came up, is stopping, a boot attempt failed, Spot gave notice | Slack: "Airflow host i-...: ..." | `cdebite-host` on the instance |
| Spend is heading past 15 USD this month | Email (SNS topic `cdebite-budget-alerts`) | AWS Budgets `cdebite-monthly` ([infra/account](../infra/account/main.tf)) |
| Something in my account is shared outside it | IAM Access Analyzer findings | `cdebite-account` analyzer |

The checks on the data itself, from source to gold, and what each one stops:

<p align="center"><img src="diagrams/gif/data_quality.gif" alt="Every data check from source to gold" width="100%"></p>

<sub>Still picture: [PNG](diagrams/png/data_quality.png) · Source: [data_quality.mmd](diagrams/src/data_quality.mmd) · [How to read my diagrams](diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Left: what can go wrong with the data. Middle: the check that catches it, and what happens to the bad data.
- Right: where I hear about it. Every problem ends in a Slack alert; dbt results also go to the Elementary report (dashed).


## Failure drills

`bash scripts/run-failure-drills.sh` breaks production on purpose, one thing at a time, and
checks the reaction. The first three are DAG runs with a `drill` param; each breaks one thing
in the place it would really break, and the rest of the run behaves as it would for real.

| Drill | What I break | What must happen |
|---|---|---|
| `stale_data` | Every load is skipped, and dbt's freshness limits drop from 26 h / 50 h to 1 minute | `check_freshness` fails (2 tries), dbt never builds gold on stale inputs, alert + red summary |
| `bad_credential` | The `bootcamp_s3.app_events` extract signs in with a broken secret key | S3 refuses it, 3 tries (2 and 4 minutes apart), alert; every other table still extracts and loads; dbt waits |
| `failing_test` | A dbt test on silver refunds (`assert_refunds_failure_drill_is_off`) returns rows | The test task fails, dbt skips `fct_refunds` and `fct_orders` (they keep their last good version), the rest of gold builds, failing rows stored, alert |
| `backfill` | Nothing: I backfill a day the host never ran | The backfill run is green and every gold table is byte for byte the same (count and `HASH_AGG`) |
| `terminate` | I terminate the host instance, as a Spot interruption would | The old host backs up as it stops, Auto Scaling launches a new one, it attaches the same volume without formatting it, every run is still there, Slack hears both |
| `restore` | Nothing: I restore the newest backup | The dump restores into a throwaway Postgres and matches the live database |

Normal runs never see a drill: the `drill` param is empty unless I trigger one with it.

## Recovery runbook

**A task failed (alert in Slack).** Open the log link, or
`bash scripts/airflow-host.sh tunnel` and the UI. Fix the cause, then clear the failed task:
Airflow reruns it and everything after it. Every step is safe to run again: dlt only brings
what is new, COPY never loads a file twice, gold merges on `_changed_at`.

**A credential stopped working.** Put the new value in SSM (same name under
`/cdebite/shared/`, SecureString, key `alias/cdebite-data`), then clear the failed extract.
The pipeline reads secrets at run time, so nothing needs a restart.

**Stale sources.** `check_freshness` names the tables. Usually a load failed earlier: its files
wait in S3 until that load task is cleared or `python -m load run <source>` runs.

**A dbt test failed.** `select * from CDEBITE_PROD.TEST_FAILURES.<test name>` shows the rows.
Gold downstream of it kept yesterday's version. Fix the data or the model, then clear the test
task.

**The host is gone or broken.** The Auto Scaling group replaces a lost instance by itself.
To replace a broken one: `bash scripts/airflow-host.sh roll`. `boot-log` shows what the new
one did.

**The data volume is lost** (AZ outage, deleted volume). Airflow's database is rebuilt from
the newest `pg_dump`:

1. `bash scripts/airflow-host.sh restore-test` first, on any running host, to pick a backup
   that restores (it prints the newest run in it).
2. Let a new host boot on a new, empty volume (infra/storage creates it; it gets formatted on
   first use). Airflow starts with an empty database.
3. On the host (`bash scripts/airflow-host.sh shell`), stop the Airflow services, restore the
   dump into Postgres and start them again:
   ```bash
   cd /opt/cdebite
   bash scripts/airflow-local.sh compose stop airflow-apiserver airflow-scheduler airflow-dag-processor airflow-triggerer
   aws s3 cp s3://<ops bucket>/airflow/pg_dump/<key>.dump /tmp/airflow.dump
   docker exec -i cdebite-postgres-1 pg_restore --username airflow --dbname airflow --clean --if-exists --no-owner < /tmp/airflow.dump
   bash scripts/airflow-local.sh up
   ```
   Airflow's Fernet key lived on the old volume, so connections and variables encrypted with
   it can't be read: my DAG keeps none (secrets come from SSM), so nothing is lost.

**Budget alert.** `bash scripts/review-security.sh` shows this month's cost by service and by
Component tag. The usual cause is the runtime left on: set `infra/runtime.json` to false.

## Reviews I run before a demo

| Script | What it shows |
|---|---|
| `bash scripts/review-security.sh` | Root MFA, leftover IAM users and keys, every role policy through IAM Access Analyzer validation, external access findings, every Checkov skip with its reason, the budget and this month's cost |
| `uv run python scripts/review_flow_logs.py --hours 6` | Every internet host my network connected to, on which ports and how much data, what knocked on my Elastic IP, and what the NAT gateway rejected |
