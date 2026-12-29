# Extract pipelines

**In one sentence:** My dlt pipelines copy whatever is new in each source into my landing bucket as Parquet files, and never change or delete a file once it's there.

<p align="center"><img src="../../docs/diagrams/gif/extraction.gif" alt="How dlt reads each source and writes landing" width="90%"></p>

<p align="center"><img src="../../docs/diagrams/png/landing_layout.png" alt="Inside the landing bucket" width="100%"></p>

How to read it:

- Grey box: the three sources, outside my network. Supabase and Google go out through the NAT gateway (fixed IP); the S3 source bucket is read through the free S3 endpoint.
- Purple arrow: passwords and keys come from Parameter Store at run time and stay in memory.
- The dashed grey arrow back from landing: dlt's bookmarks (state) live next to the data, so a new server carries on where the last one stopped.
- Second picture: where each file lands. Folders are the day it arrived (UTC).

My [dlt](https://dlthub.com/docs/intro) pipelines copy every source into the landing bucket as
Parquet. What to extract, and how, comes from the registry in
[pipeline/sources.yml](../sources.yml). Airflow starts them as commands
from their own environment in my image (`/opt/pipeline-venv`); on my laptop I run them by hand.

| Pipeline | Source | How it loads | Reads with |
|---|---|---|---|
| `supabase` | 6 tables in the `cde_capstone_project` schema, through the session pooler | 5 incremental on a cursor (`updated_at`, or `created_at` for order_items), couriers as a full copy | [sql_database](https://dlthub.com/docs/dlt-ecosystem/verified-sources/sql_database), pyarrow backend |
| `bootcamp_s3` | `app_events` and `driver_gps_pings` Parquet in the S3 source bucket | New files only, by modification time | [filesystem source](https://dlthub.com/docs/dlt-ecosystem/verified-sources/filesystem/basic) with that bucket's access key |
| `sheets` | 4 Google Sheets | A full copy every run, every cell as text | gspread with my read-only service account |

## One extract, step by step

What happens when `python -m pipeline.extract run supabase --tables orders --json` starts:

1. `__main__.py` loads `pipeline/sources.yml` through `registry.py`. If a rule is broken, or `orders` isn't in it, the command stops here, before it signs in anywhere.
2. The source's `kind` is `postgres`, so it asks `sources/postgres.py` for the table. That file reads the credentials from SSM, opens the connection over TLS, and describes the table to dlt: its key, its cursor, append only.
3. `pipeline.py` creates a dlt pipeline named `cdebite_supabase` that writes to landing. If this machine has never run it, dlt first fetches its saved state from landing.
4. dlt reads the bookmark for `orders`: the highest `updated_at` it has seen. It asks Postgres only for rows at or after it, and drops the ones it already has.
5. The rows become a Parquet file on local disk. Each gets `_dlt_load_id` and `_dlt_id`.
6. dlt uploads the file, then the new bookmark. If the upload fails, the saved bookmark doesn't move, so no row is skipped: the next run picks the same ones up.
7. The command prints how many rows each table got as one line of JSON, and Airflow reads it.

## How each kind of source is read

**Postgres** (`sources/postgres.py`). The rows come out as Arrow tables, so Postgres types survive: a `numeric(12,2)` stays a decimal and never becomes a float. Table names are matched in lower case, because the source may write them with capitals.

**Parquet files in S3** (`sources/s3_parquet.py`). dlt lists the files under the table's prefix and keeps those with a newer modification time than its bookmark. I don't use the date in the path: files can land up to 55 days after the day they're about, and a filter on the path would miss them. Two columns are added to every row, `_source_file` and `_source_modified_at`, so any row can be traced to the file it came from.

**Google Sheets** (`sources/google_sheets.py`). It reads the first tab. The first row is the header, blank rows are dropped, short rows are filled up with empty text. It refuses an empty sheet, a blank header or two columns with the same name, because each of those means someone changed the sheet by accident.

## The bookmark in action

This is what `test_postgres_incremental_and_full_refresh` proves, with a table of three users:

| Run | What happened before it | Rows landed | Why |
|---|---|---|---|
| 1 | Nothing | 3 | First time, everything is new |
| 2 | Nothing changed | 0 | No `updated_at` past the bookmark |
| 3 | One user's email changed | 1 | Only that row, with its new email |
| 4 | A brand new server, empty disk | 0 | It got the bookmark back from landing |

Landing now has 4 rows for 3 users. The old email is still there, and dbt picks the newest version.

Couriers have no "last changed" column, so they land in full every time: 2 rows on every run.

## Landing layout

```text
<landing bucket>/
  supabase/orders/2026/12/11/1796986071.7228496.922a7a0bf4.parquet
  supabase/_dlt_loads/ ... _dlt_pipeline_state/ ... _dlt_version/
  bootcamp_s3/app_events/2026/12/11/...
  sheets/support_refunds_disputes/2026/12/11/...
```

- The date folders are the load date in UTC, not the business date.
- Every row has `_dlt_load_id` (the run) and `_dlt_id` (the row). Rows from the S3 source bucket
  also have `_source_file` and `_source_modified_at`.
- Sheet cells stay raw strings. Typing and cleaning happen in dbt, where they are tested.

## Rules the code keeps

- Append only. Every table loads with `write_disposition=append`, and dlt's clean-up of old
  state files is off (`max_state_files=0`). Nothing here deletes or overwrites a file, which is
  why the host role has no `s3:DeleteObject`.
- State lives in landing. dlt saves its cursors next to the data, so a new host with an empty
  `~/.dlt` restores them on the first run and carries on where the last host stopped.
- Secrets come from SSM at run time and stay in memory.
- No telemetry: dlt's anonymous usage pings are off.

## How I run it

```bash
aws sso login
set -a; source .env; set +a                # LANDING_BUCKET_URL, AWS_PROFILE, SSM_PREFIX
uv run python -m pipeline.extract list              # what the registry says
uv run python -m pipeline.extract run supabase
uv run python -m pipeline.extract run bootcamp_s3
uv run python -m pipeline.extract run sheets --tables marketing_campaigns_promos
uv run pytest                              # the tests use fake sources and a temp folder
```

The sheets pipeline finds each sheet through `google/sheet_ids` in SSM. I fill that once with
`uv run python scripts/store-sheet-ids.py`, which reads the IDs from my `.env`.

## Files

| File | What it does |
|---|---|
| `registry.py` | The registry's rules (pydantic). `python -m pipeline.extract.registry` checks the file; pre-commit and CI run it. |
| `pipeline.py` | The landing destination and one `run_source` that every pipeline goes through. |
| `secrets.py` | Reads SSM parameters into memory. |
| `sources/postgres.py`, `sources/s3_parquet.py`, `sources/google_sheets.py` | Build the dlt resources for each kind of source. |
| `__main__.py` | The `list` and `run` commands. |

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [pipeline/sources.yml](../sources.md) | Which tables, their keys, how each loads, which secrets |
| Reads | SSM Parameter Store `/cdebite/shared/*` | Supabase credentials, the S3 source bucket's keys, Google key, sheet IDs |
| Writes | Landing bucket ([infra/modules/storage](../../infra/modules/storage/README.md)) | Parquet files and dlt state |
| Started by | [airflow/](../../airflow/README.md) through [orchestration/runner.py](../orchestration/README.md) | `python -m pipeline.extract run <source> --tables <table> --json` |
| Read next by | [pipeline/load/](../load/README.md) | The files it just landed |
| Tested by | [tests/extract](../../tests/README.md) | Fake sources and a temp folder |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Supabase: authentication failed | Password changed in Supabase | Task log in Airflow | Put the new value in SSM `supabase/credentials`, clear the task |
| Supabase: connection refused or timeout | Runtime off (no NAT), or the pooler banned my IP after failed logins | `cat infra/runtime.json`; Supabase dashboard | Switch the runtime on; fix the password and wait for the ban to lift |
| S3 source: `InvalidAccessKeyId` or `AccessDenied` | The key was rotated or revoked | Task log | New key in SSM `bootcamp/aws_access_key_id` and `bootcamp/aws_secret_access_key` |
| Sheets: 403 or 404 | Sheet no longer shared with the service account, or its ID changed | Open the sheet's sharing settings | Share with `cdebite-sheets-reader@...`, or rerun `scripts/store-sheet-ids.py` |
| Extract green but 0 rows every day | Nothing new in the source (it is static), or the cursor is ahead | `python -m pipeline.extract run <source> --json` shows rows | Expected for static data; full-copy tables still load |
| `AccessDenied` writing to landing | Request didn't go through the S3 endpoint, or wrong bucket in `.env` | The `AccessDenied` message names the bucket and key | Check `LANDING_BUCKET_URL`; on the server, the endpoint routes |
| Two tables of one source fight over state | Ran outside Airflow's pool | Airflow pools page | Run a source's tables one at a time (the pool does this) |
