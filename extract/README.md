# Extract pipelines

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
