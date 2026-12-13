# Source profiling

**In one sentence:** The notebooks I ran against every source before writing any pipeline code, to choose load types, grains and history from real numbers.



Before I wrote any extract or dbt code, I profiled all 12 source entities to pick sync modes,
fact grains, SCD2 dimensions and the incremental strategy from real numbers. The findings live
in [docs/source-profile.md](../../docs/source-profile.md).

| File | What it does |
|---|---|
| `sources.py` | Reads my secrets from SSM into memory, attaches Supabase to DuckDB read-only, opens the bootcamp bucket with the bootcamp key, loads the 4 sheets as raw text, and holds the PII-safe profiling helpers. |
| `01_supabase.ipynb` | The 6 transactional tables: sizes, keys, cursor fitness, text grime, lifecycle, payment retries, money checks, orphan keys, daily volume. |
| `02_s3_events.ipynb` | `app_events` and `driver_gps_pings`: layout, file sizes, schema drift, duplicate IDs, late data, value ranges, joins back to Supabase. |
| `03_sheets.ipynb` | The 4 sheets: raw vs cleaned headers, blanks, duplicates, formats, keys, effective dates. |
| `counts.py` | Saves row counts for every entity to `snapshot.json`, or compares live counts with it. |

## How I run it

Everything runs on my laptop. It reads from the sources and writes nothing to them.

```bash
aws sso login
uv sync --group profiling
code analysis/profiling/01_supabase.ipynb   # pick the .venv kernel, then Run All
uv run --group profiling python analysis/profiling/counts.py --write
bash scripts/check-source-profile.sh
```

## Rules I follow here

- Cells return counts, ranges and shapes (`9999-99-99`), never customer rows. Text min and max
  are hidden, and emails are only profiled by domain.
- The `nbstripout` pre-commit hook strips outputs before every commit, because this repo is public.
- Profiling libraries live in the `profiling` uv group, so the Airflow image never installs them.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | The three sources, read only | Through DuckDB, with secrets from SSM |
| Wrote | [docs/source-profile.md](../../docs/source-profile.md) | Findings and decisions |
| Shaped | [config/sources.yml](../../config/README.md), [dbt/](../../dbt/README.md) | Load types, keys, cleaning rules |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Notebook can't reach Supabase | SSO expired or secrets missing | `aws sts get-caller-identity` | `aws sso login` |
| Commit refused: notebook has outputs | nbstripout strips them | pre-commit output | Commit again; outputs never go in the public repo |
