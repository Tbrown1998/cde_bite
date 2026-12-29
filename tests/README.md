# tests

**In one sentence:** Fast automated tests for my Python code that run on my laptop and on every pull request in a few seconds, with no cloud accounts needed.

| File | What it proves |
|---|---|
| `test_sources.py` | `pipeline/sources.yml` says what I mean it to say, and a mistyped field name fails |
| `test_extract.py` | Real dlt runs into a temporary folder, for each kind of source: a second run brings only what's new (or a full copy), a brand-new server carries on from the saved bookmark, nothing in landing changes or disappears, sheet values stay text |
| `test_load.py` | The SQL the loader sends, and how it counts files and rows from Snowflake's answer |

Only the sign-ins are faked: SQLite stands in for Postgres, a folder of Parquet files for the S3 source bucket, a list of rows for a Google Sheet, and a small fake cursor for Snowflake. Everything after that is the same code that runs at night.

dbt has its own tests (228 of them) inside [dbt/](../dbt/README.md), and they run against real data in Snowflake.

What they can't tell me is whether Snowflake accepts the SQL, or whether a role is missing a permission. The dbt build on each pull request and the nightly run cover that.

## One test, explained

`test_postgres_brings_only_changed_rows` is the one I'd read first, because it's the pipeline's main promise:

1. Make a database with 3 users and extract it. Expect 3 rows.
2. Extract again with nothing changed. Expect 0 rows.
3. Change one user's email. Expect exactly 1 row.
4. Extract from an empty working folder, like a new server. Expect 0 rows: the bookmark came back from landing.
5. Compare every file in landing with how it was after step 2. None may be gone or different.

## How I run them

```bash
uv sync                          # once
uv run pytest                    # everything
uv run pytest -k postgres        # just the ones whose name has "postgres" in it
```

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Tests | [pipeline/](../pipeline/README.md) | Every file in it except `slack.py` and `ssm.py`, which only make one call each |
| Run by | [.github/workflows/quality.yml](../.github/workflows/README.md) | The `quality-gates` check |

## When it breaks

| Symptom | Likely cause | Fix |
|---|---|---|
| `test_the_real_file` fails on the number of tables | I added or removed a table | Change the number in the test |
| `Extra inputs are not permitted` | A field in `sources.yml` is misspelt | Fix the name; the allowed ones are in `pipeline/sources.py` |
| `ModuleNotFoundError` | Packages not installed | `uv sync`, then run with `uv run` |
