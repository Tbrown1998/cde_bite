# dbt project

**In one sentence:** My dbt project turns bronze into cleaned silver tables and a tested gold star schema inside Snowflake, in one run, and stops before bad data reaches gold.

<p align="center"><img src="../docs/diagrams/gif/dbt_layers.gif" alt="Bronze to silver to gold" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/dbt_layers.png) · Source: [dbt_layers.mmd](../docs/diagrams/src/dbt_layers.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

<p align="center"><img src="../docs/diagrams/gif/data_quality.gif" alt="Where bad data is caught" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/data_quality.png) · Source: [data_quality.mmd](../docs/diagrams/src/data_quality.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

<p align="center"><img src="../docs/diagrams/png/gold_star_schema.png" alt="The gold star schema" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/gold_star_schema.png) · Source: [gold_star_schema.mmd](../docs/diagrams/src/gold_star_schema.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- First picture: the three layers left to right; the yellow box is the tests that guard every hop.
- Second: each kind of bad data, where it's caught (light blue) and how I hear about it (green).
- Third: the gold tables and how they join. Each line says what one row in one table means to the other.

Turns bronze (`CDEBITE_RAW.BRONZE`, loaded by `load/`) into silver and gold on Snowflake.
The model design, the bus matrix and the ERD are in [docs/data-model.md](../docs/data-model.md).

| Layer | Folder | Prod schema | Materialized |
|---|---|---|---|
| Sources | `models/silver/staging/_bronze__sources.yml` | `CDEBITE_RAW.BRONZE`, `AUDIT` | n/a |
| Staging | `models/silver/staging/<source>/stg_*` | `CDEBITE_PROD.SILVER` | tables |
| Intermediate | `models/silver/intermediate/int_*` | `CDEBITE_PROD.SILVER` | tables |
| Dimensions | `models/gold/dimensions/dim_*` | `CDEBITE_PROD.GOLD` | tables |
| Facts | `models/gold/facts/fct_*` | `CDEBITE_PROD.GOLD` | incremental, merge |

In dev and CI the schemas get a prefix (`DBT_TOSIN_SILVER`, `PR_12_GOLD`), set in
`macros/generate_schema_name.sql`. Failing test rows land in `..._TEST_FAILURES`.

## Its own environment

dbt-core 1.12 needs `pathspec<1.1` and Airflow 3.4 pins 1.1.1, so dbt can't share
Airflow's Python. This folder is its own uv project with its own `.venv` and `uv.lock`.

```bash
uv sync --project dbt          # from the repo root, creates dbt/.venv
cd dbt
uv run dbt deps                # dbt_utils, dbt_expectations, elementary
```

I stay on dbt Core 1.12: dbt v2 (the `dbt` binary) can't sign in to Snowflake with
workload identity yet, and every login in this project is keyless.

## Running it on my laptop

dbt signs in with my AWS session as `LAPTOP_ADMIN` and works as `TRANSFORMER`
(see `profiles.yml`). No password or key.

```bash
eval "$(aws configure export-credentials --format env)"
export SNOWFLAKE_ACCOUNT=ZKFALNQ-WD90724 SNOWFLAKE_USER=LAPTOP_ADMIN
cd dbt
uv run dbt build                          # every model, data test and unit test, into CDEBITE_DEV
uv run dbt build --select +fct_orders     # one fact and everything it needs
uv run dbt source freshness               # are the daily full-copy sources fresh?
DBT_TARGET=prod uv run dbt build          # production schemas
```

`bash scripts/check-dbt-models.sh` proves the whole thing end to end.

## Pull request builds

Every pull request that changes a model, test, seed or a macro a model uses gets a real build
on Snowflake before it can merge ([`.github/workflows/dbt.yml`](../.github/workflows/dbt.yml),
required check `dbt-pr-build`):

1. dbt parses `main` for the prod target: that manifest is what production runs.
2. `dbt ls --select state:modified+` compares the pull request with it: the changed nodes and
   everything downstream. Nothing selected means nothing signs in, and the check passes.
3. Elementary's tables, then `dbt build --select state:modified+ --defer` into
   `CDEBITE_CI.PR_<number>_*`. Models the pull request didn't change are read from production
   (`--defer`), not rebuilt, so a one-model change builds one model and its tests.
4. When the pull request closes, merged or not, `dbt-pr-cleanup` runs
   `dbt run-operation drop_pr_schemas` and every `PR_<number>*` schema is gone.

CI signs in as `CI_DBT` through the `cdebite-github-dbt` AWS role (no password, no key). Its
role, `CI_TRANSFORMER`, reads bronze and production but can only build in `CDEBITE_CI`.
`bash scripts/check-dbt-pr-builds.sh` proves it with a throwaway pull request.

The same comparison on my laptop, to see what a pull request would build:

```bash
git worktree add /tmp/main main
(cd /tmp/main/dbt && uv sync --quiet && uv run dbt deps --quiet && \
  DBT_TARGET=prod SNOWFLAKE_ACCOUNT=parse-only SNOWFLAKE_USER=parse-only uv run dbt parse --quiet)
uv run dbt ls --select state:modified+ --state /tmp/main/dbt/target
git worktree remove /tmp/main
```

## Contracts, tests and Elementary

Every gold model has an enforced contract (column names, data types, `not_null`
constraints) in its YAML; `macros/contracts.sql` casts the final select to those types.
Failing test rows land in `<schema>_TEST_FAILURES`, one table per test.

Elementary (the dbt package) writes every run and test result to `<schema>_ELEMENTARY`.
Its CLI turns that into an HTML report:

```bash
uv sync --project dbt --group report     # adds edr, kept out of the main group
cd dbt
uv run edr report --profiles-dir . --profile-target dev --config-dir edr
explorer.exe "$(wslpath -w edr_target/elementary_report.html)"
```

`uv run dbt docs generate && uv run dbt docs serve` shows the docs site with lineage.

## How the incremental facts work

Every intermediate model carries `_changed_at`: when the row's current content first
reached bronze. A fact keeps the newest `_changed_at` it has merged, and the next run
only reads rows past it, then merges on the fact's key.

I use `_changed_at` instead of bronze `_LOADED_AT` because couriers and the four sheets
land a full copy every day: by `_LOADED_AT` every row would look new on every run.
`_changed_at` only moves when a value really changes, and files that land weeks late
still count as new, because the filter is on load time, never on event time.

`fct_orders` is an accumulating snapshot that depends on payments, items, refunds,
pings, shifts and contracts. It collects every order touched by any of them since the
last run and rebuilds just those orders.

## Assumptions in the margin

`fct_orders.net_contribution_margin` = commission + delivery fee - discount - courier
cost - approved refund (delivered orders), or minus the approved refund (cancelled).

- Discounts are paid by CDEBite, not the restaurant.
- Peak hours are 12:00 to 14:00 and 19:00 to 21:00 Lisbon time (`peak_hours` in
  `dbt_project.yml`).
- Courier cost is the time from pickup to delivery at the courier's hourly rate, plus
  the peak bonus. The rate comes from the shift covering the delivery, else the
  courier's first shift that Lisbon day, else their average rate. Idle shift time isn't
  charged to orders; `fct_courier_shifts.pay_not_charged_to_orders` shows it.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | `CDEBITE_RAW.BRONZE` from [load/](../load/README.md) | Every source table as it arrived |
| Reads | [config/sources.yml](../config/README.md) names | Source names in `_bronze__sources.yml` match |
| Writes | `CDEBITE_PROD.SILVER`, `GOLD`, `TEST_FAILURES`, `ELEMENTARY` | Tables, failing rows, run results |
| Started by | [airflow/](../airflow/README.md) through Cosmos | `dbt build` once, a task per model and test |
| Built in | [docker/](../docker/README.md) | `/opt/dbt-venv`, packages and manifest baked in |
| Checked by | [.github/workflows/dbt.yml](../.github/README.md) | `dbt-pr-build` on every pull request |
| Read by | Power BI | Gold only, as `REPORTER` |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| A test task failed | The data broke a rule | `select * from cdebite_prod.test_failures.<test>` | Fix the data or the rule; facts after it kept yesterday's version |
| A model failed: contract error | A column's type or name changed | Task log names the column | Change the model or the contract in its YAML |
| `check_freshness` failed | A full-copy source didn't load today | `dbt source freshness` output | Clear the source's load task, then freshness |
| Incremental fact missing rows | `_changed_at` didn't move for a late change | Compare with a full refresh: `dbt build --select <fct> --full-refresh` in dev | Fix the intermediate model's `_changed_at` |
| Times off by hours | A bare timestamp literal took the session time zone | Look for `'...'::timestamp_tz` in the model | Use the `beginning_of_time()` / `end_of_time()` macros |
| `dbt_project.yml` red in VS Code | dbt Power User uses the wrong Python | Bottom bar shows the interpreter | Pick `dbt/.venv/bin/python` |
