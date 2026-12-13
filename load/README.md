# Bronze loader

**In one sentence:** My loader tells Snowflake to copy each new landing file into its bronze table exactly once, and records every file it loaded or skipped.

<p align="center"><img src="../docs/diagrams/gif/bronze_load.gif" alt="Landing file to bronze row" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/bronze_load.png) · Source: [bronze_load.mmd](../docs/diagrams/src/bronze_load.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Grey dashed arrow 1: the load task (on the Airflow server) only sends the COPY command. Snowflake does the reading.
- Purple arrow 2: Snowflake reads my bucket through an AWS role it may assume only with my external ID.
- Blue arrows 3 and 4: rows move from the files into bronze.
- Arrow 5: every file gets a row in `AUDIT.FILE_LOADS`, loaded or not.

My loader copies every landing file into Snowflake with
[COPY INTO](https://docs.snowflake.com/en/sql-reference/sql/copy-into-table), one bronze table per
table in [config/sources.yml](../config/sources.yml). Airflow starts it as a command from its own
environment in my image (`/opt/pipeline-venv`), one table at a time right after that table's
extract; on my laptop I run it by hand.

```text
landing bucket                                  CDEBITE_RAW
  supabase/users/2026/12/11/*.parquet   --->      BRONZE.SUPABASE__USERS
  bootcamp_s3/app_events/.../*.parquet  --->      BRONZE.BOOTCAMP_S3__APP_EVENTS
  sheets/support_refunds_disputes/...   --->      BRONZE.SHEETS__SUPPORT_REFUNDS_DISPUTES
                                                  AUDIT.FILE_LOADS  (one row per file per COPY)
```

## How a table loads

1. If the bronze table doesn't exist yet, the loader creates it from the files with
   [INFER_SCHEMA](https://docs.snowflake.com/en/sql-reference/functions/infer_schema) and
   `CREATE TABLE ... USING TEMPLATE`. Column names are upper case and every column is nullable.
2. It makes sure the three load columns are there: `_LANDING_FILE` (path in landing),
   `_LANDING_FILE_ROW` (row number in that file) and `_LOADED_AT` (when Snowflake read the file).
3. It runs one COPY INTO over the table's whole landing folder with `MATCH_BY_COLUMN_NAME`,
   `INCLUDE_METADATA` for the load columns and `ON_ERROR = SKIP_FILE`.
4. It writes every file in the COPY result to `AUDIT.FILE_LOADS` with the run ID.

## Rules it keeps

- Each file loads once. Snowflake keeps 64 days of load history per table and COPY skips any file
  it already loaded, so a rerun or a retry never duplicates rows. I never use
  `FORCE`. Files older than 64 days that were never loaded are skipped too (Snowflake can't tell
  if they were), which is why my check compares landing with bronze file by file.
- Bronze is append-only. Nothing updates or deletes rows; full refresh tables (couriers and the
  sheets) get a new copy per load, and silver picks the latest.
- A bad file is quarantined, not moved. COPY skips the whole file, bronze stays clean, and the file
  shows up in `AUDIT.FILE_LOADS` with `STATUS = 'LOAD_FAILED'` and the first error. It's retried
  on the next run, so once the cause is fixed (for example a schema change) it loads by itself.
- New source columns just appear. Every bronze table has
  [schema evolution](https://docs.snowflake.com/en/user-guide/data-load-schema-evolution) on.
  Snowflake applies one schema change per COPY, so the loader runs COPY again (up to 5 times) when
  it says the evolution is incomplete. Existing column types never change.
- The run ID lives per file in `AUDIT.FILE_LOADS`, not on every row: COPY can't add a constant
  column while matching by name. Join on `_LANDING_FILE = FILE_NAME` to get it. Every row also
  keeps dlt's `_dlt_load_id` from the extract run.
- Least privilege. It signs in with workload identity (no password) and runs as `LOADER` with
  secondary roles off, even from my laptop where my user also holds `SYSADMIN`. LOADER owns the
  bronze and audit tables; TRANSFORMER and REPORTER read them through future grants.

## Finding quarantined files

```sql
select run_id, bronze_table, file_name, first_error, recorded_at
from cdebite_raw.audit.file_loads
where status <> 'LOADED'
qualify row_number() over (partition by bronze_table, file_name order by recorded_at desc) = 1
order by recorded_at desc;
```

A file that loaded on a later run has a newer `LOADED` row, so this keeps only files still out.

## How I run it

```bash
aws sso login
set -a; source .env; set +a                           # SNOWFLAKE_ACCOUNT, SNOWFLAKE_USER=LAPTOP_ADMIN
eval "$(aws configure export-credentials --format env)" # the Snowflake driver signs with these
uv run python -m load list                            # which bronze table each registry table feeds
uv run python -m load run supabase
uv run python -m load run all --json
uv run pytest tests/load                              # fake Snowflake cursor, no account needed
bash scripts/check-bronze-load.sh                     # proves it against my real account
```

Exit codes: 0 when every table ran (skipped files are reported, not fatal), 1 on any error, and
3 with `--strict` when at least one file was skipped.

## Files

| File | What it does |
|---|---|
| `targets.py` | Maps a registry table to its bronze table name and landing folder. |
| `bronze.py` | The SQL (create, load columns, COPY, audit) and the load loop with its retry. |
| `connection.py` | Signs in to Snowflake as LOADER with workload identity. |
| `__main__.py` | The `list` and `run` commands. |

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [config/sources.yml](../config/README.md) | Which bronze table each source table feeds |
| Reads | Landing bucket, through the stage `CDEBITE_RAW.LANDING.LANDING_FILES` | Parquet files from [extract/](../extract/README.md) |
| Writes | `CDEBITE_RAW.BRONZE`, `CDEBITE_RAW.AUDIT.FILE_LOADS` | Rows, plus a record per file |
| Uses | [infra/snowflake](../infra/snowflake/README.md) | The `LOADER` role, the stage, the file format, workload identity |
| Started by | [airflow/](../airflow/README.md) | `python -m load run <source> --tables <table> --json`, right after that table's extract |
| Read next by | [dbt/](../dbt/README.md) | Bronze tables are dbt's sources |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Snowflake refuses the login | IP not on the network policy, or the AWS role isn't mapped to the user | Task log; `bash scripts/check-snowflake.sh` | [networking](../docs/networking.md#when-it-breaks), [security](../docs/security.md#when-it-breaks) |
| Task green, `files_skipped` above 0 | A file couldn't be read (corrupt, or a type clash) | The quarantine query above | Fix the cause; the file loads by itself next run |
| `Access Denied` reading the stage | Snowflake's AWS user or external ID no longer matches the landing role's trust | `DESC INTEGRATION CDEBITE_LANDING_S3` | Set `snowflake_iam_user_arn` in `infra/iam/terraform.tfvars` and apply |
| New column missing in bronze | Schema evolution needs one COPY per change; it gave up after 5 | `AUDIT.FILE_LOADS` first error | Run the load again; it carries on |
| `No active warehouse` | `SNOWFLAKE_WAREHOUSE` empty and `CDEBITE_WH` missing | `SHOW WAREHOUSES` | Re-apply `infra/snowflake` |
| A file older than 64 days never loaded | Snowflake forgets load history after 64 days and skips unknown old files | `bash scripts/check-bronze-load.sh` compares landing and bronze | Load it on purpose with a one-off COPY of that file |
