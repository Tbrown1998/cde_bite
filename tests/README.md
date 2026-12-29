# tests

**In one sentence:** Fast automated tests for my Python code (extract, load and orchestration) that run on my laptop and on every pull request, with no cloud accounts needed.

How it fits:

```text
extract/        ->  tests/extract/        real dlt runs into a temporary folder
load/           ->  tests/load/           the bronze loader against a fake Snowflake cursor
orchestration/  ->  tests/orchestration/  the runner, the run audit and the Slack text
```

dbt has its own tests (243 of them) inside [dbt/](../dbt/README.md), and they run against real data in Snowflake. The tests here cover only the Python code around it.

## What's here

| File | What it proves |
|---|---|
| `extract/test_registry.py` | The real `pipeline/sources.yml` passes the registry rules, and each of 15 kinds of mistake fails (a missing cursor, a cursor on a full copy table, a secret outside the SSM folder, a duplicate table, an unknown field, and so on) |
| `extract/test_pipelines.py` | For each kind of source (Postgres, S3 files, Google Sheets): every landed row has `_dlt_load_id` and `_dlt_id` in the right folder, a second run brings only what is new (or a full copy for full copy tables), nothing in landing is deleted or rewritten, sheet values stay raw text |
| `extract/conftest.py` | Shared fakes: a temporary folder in place of the landing bucket, SQLite in place of Postgres, a folder of Parquet files in place of the S3 source, a list of rows in place of a sheet |
| `load/test_bronze.py` | The exact `COPY INTO` SQL the loader sends, and how it reads Snowflake's results (files loaded, skipped, rows) |
| `orchestration/test_runner.py` | Reading the registry, picking the JSON result out of a program's output, the freshness command and its results |
| `orchestration/test_run_audit.py` | The run status (a failed or never-run task makes the run `FAILED`), the per-source totals, and the Slack message text |

None of these tests signs in anywhere. The real cloud version of the same promises is every daily run, which the run audit records.

## How they work without the cloud

Each real system has a stand-in that behaves the same way for the part I'm testing:

| Real thing | Stand-in | Why it's good enough |
|---|---|---|
| Landing bucket | A temporary folder | dlt writes to a folder with the same code it uses for S3 |
| Supabase | A SQLite file with two tables | dlt reads both through SQLAlchemy |
| The S3 source bucket | A folder of small Parquet files | Same file listing, same modification times |
| A Google Sheet | A list of rows | The code that reads the sheet is passed in, so a test can pass its own |
| Snowflake | `FakeCursor`: writes down every statement and gives back a prepared answer | The loader's job is to send the right SQL and understand the reply. Both can be checked without a database |
| The pipeline's commands, Slack | Swapped for the length of one test | Nothing is started or sent |

What they can't tell me is whether Snowflake accepts the SQL, or whether a role is missing a permission. The dbt build on each pull request and the nightly run cover that.

## One test, explained

`test_postgres_incremental_and_full_refresh` is the one I'd read first, because it's the pipeline's main promise:

1. Make a database with 3 users and 2 couriers, and extract both. Expect 3 and 2 rows.
2. Fingerprint every file in landing.
3. Extract again with nothing changed. Expect 0 users and 2 couriers, since couriers always land in full.
4. Compare the fingerprints. No file may be gone or different.
5. Change one user's email. Expect exactly 1 row.
6. Extract from an empty working folder, like a new server. Expect 0 users: the bookmark came back from landing.

## Adding one

- A new table in `sources.yml` needs no new test, because the tests read the real file. `test_registry.py` and `test_bronze.py` do have the number of tables in them (12), so that goes up by one in both.
- A new rule in `registry.py` gets a new line in the list in `test_registry.py`: the mistake, and the words the error should contain.
- A new kind of source gets a stand-in in `conftest.py` or next to its test, and the same three checks: columns, second run, nothing deleted.

## Run them

```bash
uv sync                          # once: installs pytest and the pipeline's libraries
uv run pytest -q                 # all of them, about a minute
uv run pytest tests/load -q      # one folder
uv run pytest -k registry -q     # by name
```

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Tests | [pipeline/extract/](../pipeline/extract/README.md), [pipeline/load/](../pipeline/load/README.md), [pipeline/orchestration/](../pipeline/orchestration/README.md), [sources.yml](../pipeline/sources.md) | Imports their code |
| Run by | `quality-gates` in [.github/workflows/quality.yml](../.github/workflows/README.md) | Every pull request and every push to `main` |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `ModuleNotFoundError` | The environment is out of date | `uv sync` and run again | `uv sync` after every pull |
| `test_registry` fails after I edited `sources.yml` | The change breaks a rule | The failure names the rule | Fix the entry; the rules are in `pipeline/extract/registry.py` |
| `test_bronze` fails after a loader change | The SQL the loader sends changed | The test diff shows old and new SQL | If the change is on purpose, update the expected SQL in the test |
| Passes on my laptop, fails in CI | A different Python or lock | The CI log's first lines show versions | `uv lock` and commit `uv.lock` |
