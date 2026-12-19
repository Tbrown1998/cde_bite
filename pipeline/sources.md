# config

**In one sentence:** `sources.yml` is the one list of every table my pipeline pulls, and the rest of the repo reads it, so adding a table here adds it everywhere.

<p align="center"><img src="../docs/diagrams/gif/source_registry.gif" alt="sources.yml and the four parts of the repo that read it" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/source_registry.png) · Source: [source_registry.mmd](../docs/diagrams/src/source_registry.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Moving blue arrows: who reads the file and what they get from it.
- Dashed arrows: the checks that stop a bad edit before it reaches the nightly run.

## What's in sources.yml

Three sources, twelve tables. Every table has a key (the column that makes a row unique) and a load type.

| Source | What it is | Tables | Load type |
|---|---|---|---|
| `supabase` | The CDEBite app database (Postgres on Supabase) | `users`, `restaurants`, `orders`, `payments` | `incremental` on `updated_at` |
| | | `order_items` | `incremental` on `created_at` (items are never edited) |
| | | `couriers` | `full_refresh_append` |
| `bootcamp_s3` | Parquet files in the bootcamp's S3 bucket | `app_events`, `driver_gps_pings` | `new_files` |
| `sheets` | Four Google Sheets kept by hand by the business | `courier_shifts_incentives`, `marketing_campaigns_promos`, `restuarant_commission_contracts`, `support_refunds_disputes` | `full_refresh_append` |

The three load types, in plain words:

- `incremental`: bring only the rows whose cursor column moved past the highest value seen last time. Fast, and catches edits.
- `full_refresh_append`: copy the whole table every run and keep it next to the earlier copies. Used for small tables with no reliable "last changed" column. Nothing is replaced, so I can still spot deleted rows later.
- `new_files`: bring only files whose modification time is newer than last time.

The file also sets where each file lands in the landing bucket: `<source>/<table>/YYYY/MM/DD/<load id>.<file id>.parquet`, with the date in UTC (see [landing_layout](../docs/diagrams/png/landing_layout.png)).

Secrets are only names here (for example `supabase/credentials`). The values live in AWS SSM Parameter Store under `/cdebite/shared/`, encrypted with my data key, and are read at run time. No password, key or sheet ID is in this repo.

## Who reads it

| Reader | What it takes |
|---|---|
| [pipeline/extract/](extract/README.md) | What to pull from each source, the cursor, and which secrets to read |
| [pipeline/load/](load/README.md) | One bronze table per table, same name |
| [airflow/dags](../airflow/README.md) (through `pipeline/orchestration/runner.py`) | An `extract`, `new_rows` and `load` task per table, and which run in parallel |
| [dbt/](../dbt/README.md) sources | The same table names (written in dbt's own `sources` file, checked against this one) |

## Adding a table

1. Add it under its source with `name`, `primary_key` and `load` (and `cursor` for `incremental`).
2. Check it: `uv run python -m pipeline.extract.registry`.
3. Add it to dbt's sources and build its staging model.
4. Open a pull request. The DAG picks up the new tasks on its own once the image is released.

## The rules it must follow

`pipeline/extract/registry.py` holds the rules, and `python -m pipeline.extract.registry` checks them. Pre-commit runs it when this file changes, and so does CI. A few of them: every table has a key, `incremental` needs a cursor and the other types must not have one, S3 tables need a prefix ending in `/`, secrets must be relative names under the SSM folder, and table names are lowercase and unique. [tests/extract/test_registry.py](../tests/README.md) proves each rule fails when broken.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Read by | [pipeline/extract/](extract/README.md), [pipeline/load/](load/README.md), [pipeline/orchestration/](orchestration/README.md), [airflow/](../airflow/README.md) | The table list |
| Names match | [dbt/](../dbt/README.md) | Source table names |
| Names secrets in | AWS SSM `/cdebite/shared/` | Credentials per source |
| Baked into | The release image ([docker/](../docker/README.md)) | A change needs a new release to reach production |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Commit refused by the `source-registry` hook | The edit breaks a rule | The message names the table and rule | Fix the entry |
| A new table has no tasks in production | The server still runs the old image | `bash scripts/airflow-host.sh status` shows the release | Merge, let the image publish, set the new `image_tag`, then `bash scripts/airflow-host.sh roll` |
| An extract fails with `ParameterNotFound` | The secret name here doesn't exist in SSM | `aws ssm get-parameter --name /cdebite/shared/<name>` | Create the secret, or fix the name |
| Incremental table brings every row each run | Wrong cursor column, or dlt's saved state was lost | The extract task's row count in Slack | Fix `cursor`; state lives next to the landing files |
