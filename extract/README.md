# Extract pipelines

**In one sentence:** My dlt pipelines copy whatever is new in each source into my landing bucket as Parquet files, and never change or delete a file once it's there.

<p align="center"><img src="../docs/diagrams/gif/extraction.gif" alt="How dlt reads each source and writes landing" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/extraction.png) · Source: [extraction.mmd](../docs/diagrams/src/extraction.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

<p align="center"><img src="../docs/diagrams/png/landing_layout.png" alt="Inside the landing bucket" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/landing_layout.png) · Source: [landing_layout.mmd](../docs/diagrams/src/landing_layout.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Grey box: the three sources, outside my network. Supabase and Google go out through the NAT gateway (fixed IP); the bootcamp bucket goes through the free S3 endpoint.
- Purple arrow: passwords and keys come from Parameter Store at run time and stay in memory.
- The dashed grey arrow back from landing: dlt's bookmarks (state) live next to the data, so a new server carries on where the last one stopped.
- Second picture: where each file lands. Folders are the day it arrived (UTC).

My [dlt](https://dlthub.com/docs/intro) pipelines copy every source into the landing bucket as
Parquet. What to extract, and how, comes from the registry in
[config/sources.yml](../config/sources.yml). Airflow starts them as commands
from their own environment in my image (`/opt/pipeline-venv`); on my laptop I run them by hand.

| Pipeline | Source | How it loads | Reads with |
|---|---|---|---|
| `supabase` | 6 tables in the `cde_capstone_project` schema, through the session pooler | 5 incremental on a cursor (`updated_at`, or `created_at` for order_items), couriers as a full copy | [sql_database](https://dlthub.com/docs/dlt-ecosystem/verified-sources/sql_database), pyarrow backend |
| `bootcamp_s3` | `app_events` and `driver_gps_pings` Parquet in the bootcamp bucket | New files only, by modification time | [filesystem source](https://dlthub.com/docs/dlt-ecosystem/verified-sources/filesystem/basic) with the bootcamp key |
| `sheets` | 4 Google Sheets | A full copy every run, every cell as text | gspread with my read-only service account |

## Landing layout

```text
<landing bucket>/
  supabase/orders/2026/12/11/1796986071.7228496.922a7a0bf4.parquet
  supabase/_dlt_loads/ ... _dlt_pipeline_state/ ... _dlt_version/
  bootcamp_s3/app_events/2026/12/11/...
  sheets/support_refunds_disputes/2026/12/11/...
```

- The date folders are the load date in UTC, not the business date.
- Every row has `_dlt_load_id` (the run) and `_dlt_id` (the row). Rows from the bootcamp bucket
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
uv run python -m extract list              # what the registry says
uv run python -m extract run supabase
uv run python -m extract run bootcamp_s3
uv run python -m extract run sheets --tables marketing_campaigns_promos
uv run pytest                              # the tests use fake sources and a temp folder
bash scripts/check-extract-pipelines.sh    # proves it all against the real sources
```

The sheets pipeline finds each sheet through `google/sheet_ids` in SSM. I fill that once with
`uv run python scripts/store-sheet-ids.py`, which reads the IDs from my `.env`.

## Files

| File | What it does |
|---|---|
| `registry.py` | The registry's rules (pydantic). `python -m extract.registry` checks the file; pre-commit and CI run it. |
| `pipeline.py` | The landing destination and one `run_source` that every pipeline goes through. |
| `secrets.py` | Reads SSM parameters into memory. |
| `sources/postgres.py`, `sources/s3_parquet.py`, `sources/google_sheets.py` | Build the dlt resources for each kind of source. |
| `__main__.py` | The `list` and `run` commands. |

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [config/sources.yml](../config/README.md) | Which tables, their keys, how each loads, which secrets |
| Reads | SSM Parameter Store `/cdebite/shared/*` | Supabase credentials, bootcamp keys, Google key, sheet IDs |
| Writes | Landing bucket ([infra/storage](../infra/storage/README.md)) | Parquet files and dlt state |
| Started by | [airflow/](../airflow/README.md) through [orchestration/runner.py](../orchestration/README.md) | `python -m extract run <source> --tables <table> --json` |
| Read next by | [load/](../load/README.md) | The files it just landed |
| Tested by | [tests/extract](../tests/README.md), `scripts/check-extract-pipelines.sh` | Fake sources, then the real ones |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Supabase: authentication failed | Password changed in Supabase | Task log in Airflow | Put the new value in SSM `supabase/credentials`, clear the task |
| Supabase: connection refused or timeout | Runtime off (no NAT), or the pooler banned my IP after failed logins | `cat infra/runtime.json`; Supabase dashboard | Switch the runtime on; fix the password and wait for the ban to lift |
| Bootcamp S3: `InvalidAccessKeyId` or `AccessDenied` | The bootcamp key was rotated or revoked | Task log | New key in SSM `bootcamp/aws_access_key_id` and `bootcamp/aws_secret_access_key` |
| Sheets: 403 or 404 | Sheet no longer shared with the service account, or its ID changed | Open the sheet's sharing settings | Share with `cdebite-sheets-reader@...`, or rerun `scripts/store-sheet-ids.py` |
| Extract green but 0 rows every day | Nothing new in the source (it is static), or the cursor is ahead | `python -m extract run <source> --json` shows rows | Expected for static data; full-copy tables still load |
| `AccessDenied` writing to landing | Request didn't go through the S3 endpoint, or wrong bucket in `.env` | `bash scripts/check-storage-and-roles.sh` | Check `LANDING_BUCKET_URL`; on the server, the endpoint routes |
| Two tables of one source fight over state | Ran outside Airflow's pool | Airflow pools page | Run a source's tables one at a time (the pool does this) |
