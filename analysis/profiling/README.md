# Source profiling

**In one sentence:** The DuckDB notebooks I ran against all 12 source tables before writing any pipeline code, to choose load types, keys, grains and history from real numbers.

What I found, with every number, is in [docs/source-profile.md](../../docs/source-profile.md).
The notebooks are how I got there. They run on my laptop only: nothing in the nightly pipeline
uses them.

## What's here

| File | What it does |
|---|---|
| `01_supabase.ipynb` | The 6 Supabase tables: sizes, keys, whether `updated_at` can be trusted, messy text, order lifecycle, payment retries, money checks, orphan keys, daily volume |
| `02_s3_events.ipynb` | `app_events` and `driver_gps_pings`: folder layout, file sizes, schema drift, repeated IDs, late data, value ranges, joins back to Supabase |
| `03_sheets.ipynb` | The 4 Google Sheets: headers, blanks, duplicates, formats, keys, effective dates |
| `sources.py` | Signs in to the three sources, read only, and holds the profiling helpers the notebooks share |
| `counts.py` | Saves the row count of every table to `snapshot.json`, or compares today's counts with it |
| `snapshot.json` | The row counts on 11 Dec 2026 |

## How I run it

```bash
aws sso login
uv sync --group profiling
code analysis/profiling/01_supabase.ipynb   # pick the .venv kernel, then Run All
```

To see whether a source has changed since the snapshot:

```bash
uv run --env-file .env --group profiling python analysis/profiling/counts.py --compare
```

Each table prints `SAME`, `GREW` or `SHRANK`.

## Keeping it safe

- The secrets are the same ones the pipeline uses. They're read from SSM Parameter Store into memory and never written to disk.
- Cells return counts, ranges and shapes (`9999-99-99`), never customer rows. The smallest and largest text values are hidden, and emails are only counted by domain.
- The `nbstripout` pre-commit hook clears every output before a commit, because this repo is public. That's why the notebooks look empty on GitHub.
- The libraries sit in their own `profiling` group in `pyproject.toml`, so the Airflow image never installs them.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | Supabase, the S3 source bucket, Google Sheets | Rows, read only, through DuckDB and pandas |
| Reads | SSM Parameter Store | The sources' sign-ins and the sheet IDs |
| Wrote | [docs/source-profile.md](../../docs/source-profile.md) | Findings and decisions |
| Shaped | [pipeline/sources.yml](../../pipeline/README.md), [dbt/](../../dbt/README.md) | Load types, keys, cleaning rules, tests |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `NoCredentialsError` or an expired token | No AWS sign-in | `aws sts get-caller-identity` | `aws sso login`, then restart the kernel |
| `ModuleNotFoundError: duckdb` | The `profiling` group isn't installed, or the wrong kernel is picked | The kernel name, top right | `uv sync --group profiling`, pick `.venv` |
| `not found in Supabase: [...]` | A table was renamed or dropped at the source | The names in the error | Update `SUPABASE_TABLES` in `sources.py` |
| Sheets: 403 or 404 | A sheet is no longer shared with the service account, or its ID changed | Open the sheet's sharing settings | Share it again, or save the new ID in `google/sheet_ids` |
| A commit stops on `nbstripout` | The notebook still had outputs, and the hook has just cleared them | `git status` | `git add` the notebook and commit again |
