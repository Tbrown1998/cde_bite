# pipeline

**In one sentence:** The Python that moves data from the sources to Snowflake bronze: `extract` copies what's new into my S3 landing bucket, `load` copies it into Snowflake.

<p align="center"><img src="../docs/diagrams/gif/source_registry.gif" alt="sources.yml and the parts of the repo that read it" width="100%"></p>

How to read it: moving blue arrows show who reads `sources.yml` and what they get from it.

## Find your way around

| File | What it does |
|---|---|
| `sources.yml` | The list of every table I pull. Start here |
| `extract/` | Copies one table from its source to landing, with dlt. One file per kind of source. [Its own README](extract/README.md) |
| `load.py` | Copies one table's new files from landing into Snowflake, with one `COPY INTO` |
| `sources.py` | Reads `sources.yml` |
| `ssm.py` | Reads a secret from AWS |
| `slack.py` | Posts a message to Slack |

Every command does one table, and Airflow runs exactly these:

```bash
python -m pipeline.extract supabase orders      # prints {"rows": 42}
python -m pipeline.load supabase orders         # prints {"files": 1, "rows": 42}
python -m pipeline.slack "hello"
```

## sources.yml

Three sources, twelve tables. Every table has a key, the column that makes a row unique.

| Source | What it is | Tables | What each run brings |
|---|---|---|---|
| `supabase` | The CDEBite app database (Postgres on Supabase) | `users`, `restaurants`, `orders`, `payments` | Rows whose `updated_at` moved past the highest value seen last time |
| | | `order_items` | The same on `created_at` (items are never edited) |
| | | `couriers` | A full copy, because it has no "last changed" column |
| `bootcamp_s3` | Parquet files in the S3 source bucket, in another AWS account | `app_events`, `driver_gps_pings` | Files newer than the newest one seen last time |
| `sheets` | Four Google Sheets kept by hand by the business | `courier_shifts_incentives`, `marketing_campaigns_promos`, `restuarant_commission_contracts`, `support_refunds_disputes` | A full copy |

A Postgres table with a `cursor` brings only changed rows; without one it's copied whole. S3 tables have a `prefix` (their folder in the bucket). Full copies are kept next to the earlier ones, so nothing in landing is ever replaced.

Secrets are only names here, for example `supabase/credentials`. The values live in AWS SSM Parameter Store under `/cdebite/shared/`, encrypted with my data key, and are read at run time.

To add a table:

1. Add it under its source with a `name`, a `primary_key`, and a `cursor` or `prefix` if it needs one.
2. Run `uv run pytest`. A mistyped field name fails here (and in CI), not in the 02:00 run.
3. Add it to dbt's sources and build its staging model.
4. Open a pull request. The DAG draws the new tasks by itself once the image is released.

## load.py

<p align="center"><img src="../docs/diagrams/gif/bronze_load.gif" alt="Landing file to bronze row" width="80%"></p>

How to read it:

- Grey dashed arrow 1: the load task only sends the `COPY INTO` command. Snowflake does the reading.
- Purple arrow 2: Snowflake reads my bucket through an AWS role it may assume only with my external ID.
- Blue arrows 3 and 4: rows move from the files into bronze.

It sends five statements, and they're the same every night:

1. `CREATE TABLE IF NOT EXISTS ... USING TEMPLATE`: on the first run Snowflake makes the table from the files themselves. Column names are upper case and every column may be empty.
2. Three `ALTER TABLE`s: turn on schema evolution, and add my two load columns, `_LANDING_FILE` (which file the row came from) and `_LOADED_AT` (when Snowflake read it).
3. `COPY INTO`: load the new files.

For `supabase orders`, the copy is:

```sql
COPY INTO CDEBITE_RAW.BRONZE.SUPABASE__ORDERS
FROM @CDEBITE_RAW.LANDING.LANDING_FILES/supabase/orders/
PATTERN = '.*[.]parquet'
FILE_FORMAT = (FORMAT_NAME = 'CDEBITE_RAW.LANDING.PARQUET_FILES')
MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
INCLUDE_METADATA = (_LANDING_FILE = METADATA$FILENAME, _LOADED_AT = METADATA$START_SCAN_TIME)
ON_ERROR = ABORT_STATEMENT
```

| Line | Why |
|---|---|
| `FROM @.../supabase/orders/` | The whole folder, every time. Snowflake remembers which files it has loaded, so I don't track that myself |
| `PATTERN` | Only Parquet |
| `MATCH_BY_COLUMN_NAME` | Columns match by name, so a file with its columns in another order still loads right |
| `INCLUDE_METADATA` | Fills my two load columns |
| `ON_ERROR = ABORT_STATEMENT` | A file it can't read stops the load and nothing from that run goes in. The task turns red and Slack tells me |

What I can count on:

- Running it again is safe. Snowflake keeps 64 days of load history per table and skips any file it already loaded.
- Bronze only grows. Nothing here updates or deletes a row; silver picks the latest.
- New source columns just appear in bronze. Snowflake adds a limited number of changes per copy, so if the first try stops there, Airflow's retry carries on.
- No password. It signs in with the server's AWS role and works as `LOADER`, which can only read landing and write bronze.

Which files went in, and when, for the last 14 days:

```sql
select file_name, status, row_count, last_load_time, first_error_message
from table(cdebite_raw.information_schema.copy_history(
    table_name => 'CDEBITE_RAW.BRONZE.SUPABASE__ORDERS',
    start_time => dateadd('day', -7, current_timestamp())))
order by last_load_time desc;
```

## Running it by hand

```bash
aws sso login
set -a; source .env; set +a
eval "$(aws configure export-credentials --format env)"   # the Snowflake driver signs in with these
uv run python -m pipeline.extract supabase orders
uv run python -m pipeline.load supabase orders
uv run pytest                                             # no cloud account needed
```

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Started by | [airflow/](../airflow/README.md) | One command per table and step |
| Reads | The three sources, and SSM Parameter Store | New rows and files; the sign-ins |
| Writes | Landing bucket ([infra/modules/storage](../infra/modules/storage/README.md)), `CDEBITE_RAW.BRONZE` | Parquet files, then rows |
| Uses | [infra/snowflake](../infra/snowflake/README.md) | The `LOADER` role, the stage, the file format |
| Read next by | [dbt/](../dbt/README.md) | Bronze tables are dbt's sources |
| Tested by | [tests/](../tests/README.md) | Every file here, with only the sign-ins faked |

## When it breaks

For extracts, see [extract/](extract/README.md#when-it-breaks).

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `isn't in pipeline/sources.yml` | A typo in the command, or an old image without the new table | The list in `sources.yml` | Fix the name, or release the new image |
| Snowflake refuses the login | IP not on the network policy, or the AWS role isn't mapped to the user | Task log | [networking](../docs/networking.md#when-it-breaks), [security](../docs/security.md#when-it-breaks) |
| A load fails on one file | The file is corrupt, or a column changed type | The task log names the file and the error | Fix the cause and clear the task. The other tables have loaded; gold waits |
| `Access Denied` reading the stage | Snowflake's AWS user or external ID no longer matches the landing role's trust | `DESC INTEGRATION CDEBITE_LANDING_S3` | Set `snowflake_iam_user_arn` in `infra/aws/terraform.tfvars` and apply |
| `No active warehouse` | `CDEBITE_WH` is missing | `SHOW WAREHOUSES` | Re-apply `infra/snowflake` |
| A file older than 64 days never loaded | Snowflake forgets load history after 64 days and skips unknown old files | The file isn't in `_LANDING_FILE` | A one-off `COPY INTO` of that file with `LOAD_UNCERTAIN_FILES = TRUE` |
| No Slack messages, pipeline fine | Webhook secret missing or wrong | The task log says `Slack message not sent` | Save `slack/alerts_webhook_url` in SSM again |
