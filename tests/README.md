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
| `extract/test_registry.py` | The real `config/sources.yml` passes the registry rules, and each of 15 kinds of mistake fails (a missing cursor, a cursor on a full copy table, a secret outside the SSM folder, a duplicate table, an unknown field, and so on) |
| `extract/test_pipelines.py` | For each kind of source (Postgres, S3 files, Google Sheets): every landed row has `_dlt_load_id` and `_dlt_id` in the right folder, a second run brings only what is new (or a full copy for full copy tables), nothing in landing is deleted or rewritten, sheet values stay raw text, and the broken credential drill breaks only the secret key |
| `extract/conftest.py` | Shared fakes: a temporary folder in place of the landing bucket, SQLite in place of Postgres, a folder of Parquet files in place of the S3 source, a list of rows in place of a sheet |
| `load/test_bronze.py` | The exact `COPY INTO` SQL the loader sends, and how it reads Snowflake's results (files loaded, skipped, rows) |
| `orchestration/test_runner.py` | Reading the registry, picking the JSON result out of a program's output, the freshness command and its results |
| `orchestration/test_run_audit.py` | The run status (a failed or never-run task makes the run `FAILED`), the per-source totals, and the Slack message text |

None of these tests signs in anywhere. The real cloud versions of the same promises are in [scripts/](../scripts/README.md): `check-extract-pipelines.sh` and `check-bronze-load.sh`.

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
| Tests | [extract/](../extract/README.md), [load/](../load/README.md), [orchestration/](../orchestration/README.md), [config/](../config/README.md) | Imports their code |
| Run by | `quality-gates` in [.github/workflows/quality.yml](../.github/README.md) | Every pull request and every push to `main` |
| Run by | `scripts/check-extract-pipelines.sh` | As one of its steps |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `ModuleNotFoundError` | The environment is out of date | `uv sync` and run again | `uv sync` after every pull |
| `test_registry` fails after I edited `sources.yml` | The change breaks a rule | The failure names the rule | Fix the entry; the rules are in `extract/registry.py` |
| `test_bronze` fails after a loader change | The SQL the loader sends changed | The test diff shows old and new SQL | If the change is on purpose, update the expected SQL in the test |
| Passes on my laptop, fails in CI | A different Python or lock | The CI log's first lines show versions | `uv lock` and commit `uv.lock` |
