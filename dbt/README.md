# dbt project

**In one sentence:** My dbt project turns bronze into cleaned silver tables and a tested gold star schema inside Snowflake, in one run, and stops before bad data reaches gold.

<p align="center"><img src="../docs/diagrams/gif/dbt_layers.gif" alt="Bronze to silver to gold" width="80%"></p>

<p align="center"><img src="../docs/diagrams/gif/data_quality.gif" alt="Where bad data is caught" width="100%"></p>

<p align="center"><img src="../docs/diagrams/png/gold_star_schema.png" alt="The gold star schema" width="100%"></p>

How to read it:

- First picture: the three layers left to right; the yellow box is the tests that guard every hop.
- Second: each kind of bad data, where it's caught (light blue) and how I hear about it (green).
- Third: the gold tables and how they join. Each line says what one row in one table means to the other.

Turns bronze (`CDEBITE_RAW.BRONZE`, loaded by `pipeline/load.py`) into silver and gold on Snowflake.
The model design, the bus matrix and the ERD are in [docs/data-model.md](../docs/data-model.md).

| Layer | Folder | Prod schema | Materialized |
|---|---|---|---|
| Sources | `models/silver/staging/_bronze__sources.yml` | `CDEBITE_RAW.BRONZE` | n/a |
| Staging | `models/silver/staging/<source>/stg_*` | `CDEBITE_PROD.SILVER` | tables |
| Intermediate | `models/silver/intermediate/int_*` | `CDEBITE_PROD.SILVER` | tables |
| Dimensions | `models/gold/dimensions/dim_*` | `CDEBITE_PROD.GOLD` | tables |
| Facts | `models/gold/facts/fct_*` | `CDEBITE_PROD.GOLD` | tables |

In dev and CI the schemas get a prefix (`DBT_TOSIN_SILVER`, `PR_12_GOLD`), set in
`macros/generate_schema_name.sql`. Failing test rows land in `..._TEST_FAILURES`.

## What's in the folder

| Path | What it is |
|---|---|
| `dbt_project.yml` | Which layer becomes what, the business settings, where failing rows go |
| `profiles.yml` | How dbt signs in, for each of the three targets |
| `packages.yml`, `package-lock.yml` | `dbt_utils`, with its exact version |
| `pyproject.toml`, `uv.lock` | dbt's own Python environment |
| `models/silver/staging/` | 12 models, one per source table |
| `models/silver/intermediate/` | 14 models: one current row for each thing, plus history, deliveries and courier cost |
| `models/gold/` | 7 dimensions and 7 facts |
| `models/**/_*.yml` | Descriptions, tests, contracts and unit tests, next to the models |
| `macros/` | SQL I'd otherwise repeat (below) |
| `tests/singular/` | 6 tests written as plain SQL |
| `sqlfluff_libs/` | Settings for the SQL linter |

The three targets decide where a build goes and as whom:

| Target | Database | Schemas | Role | Used by |
|---|---|---|---|---|
| `dev` | `CDEBITE_DEV` | `DBT_TOSIN_SILVER`, `DBT_TOSIN_GOLD` | `TRANSFORMER` | My laptop |
| `ci` | `CDEBITE_CI` | `PR_12_SILVER`, `PR_12_GOLD` | `CI_TRANSFORMER` | Pull requests |
| `prod` | `CDEBITE_PROD` | `SILVER`, `GOLD` | `TRANSFORMER` | The nightly run |

## One order, from bronze to gold

Bronze can hold the same order several times: once when it was placed, again when it was picked up, again when it was delivered.

1. **`stg_supabase__orders`** cleans every row and drops none. IDs become lower case without spaces, promo codes go from ten spellings to five, amounts become `number(12, 2)`, times become UTC.
2. **`int_orders__current`** keeps one row per order, the one with the newest `updated_at`.
3. **`fct_orders`** joins what belongs to each order: the restaurant as it was when the order was placed, the contract in force that day, payments, items, refunds, the delivery and what the courier cost.
4. It does the sums. This is order `o1` in the unit test `orders_pick_the_restaurant_version_and_margin`:

   | Part | Amount |
   |---|---|
   | Commission, 20 % of a 20.00 subtotal | + 4.00 |
   | Delivery fee | + 3.00 |
   | Discount | - 2.00 |
   | Courier | - 5.00 |
   | Approved refund | - 1.00 |
   | **Net contribution margin** | **- 1.00** |

5. `contract_columns` casts every column to the type the contract promises, and dbt replaces the table.
6. The tests on `fct_orders` run. Rows that fail are saved so I can look at them.

## The macros

| File | What it holds |
|---|---|
| `cleaning.sql` | `clean_text`, `clean_id`, `clean_name`, phone numbers, numbers and times typed by hand in a sheet, Lisbon time to UTC |
| `dimensional.sql` | Dimension keys, the "unknown" row (`-1`) for a missing match, business dates and peak hours |
| `contracts.sql` | The final select of every gold model |
| `generate_schema_name.sql` | `GOLD` in prod, `DBT_TOSIN_GOLD` in dev, `PR_12_GOLD` in CI |
| `drop_pr_schemas.sql` | Deletes a pull request's schemas. Refuses to run anywhere but `ci` |

## Its own environment

dbt-core 1.12 needs `pathspec<1.1` and Airflow 3.4 pins 1.1.1, so dbt can't share
Airflow's Python. This folder is its own uv project with its own `.venv` and `uv.lock`.

```bash
uv sync --project dbt          # from the repo root, creates dbt/.venv
cd dbt
uv run dbt deps                # dbt_utils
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

## Pull request builds

Every pull request that changes something in `dbt/` gets a real build on Snowflake before it can
merge ([`.github/workflows/dbt.yml`](../.github/workflows/dbt.yml), required check
`dbt-pr-build`):

1. If nothing in `dbt/` changed, the check passes without signing in anywhere.
2. Otherwise it runs `dbt build`, the same command as the nightly run, into the pull request's own
   schemas, `CDEBITE_CI.PR_<number>_*`. It reads the real bronze.
3. When the pull request closes, merged or not, `dbt-pr-cleanup` runs
   `dbt run-operation drop_pr_schemas` and every `PR_<number>*` schema is gone.

CI signs in as `CI_DBT` through the `cdebite-github-dbt` AWS role (no password, no key). Its
role, `CI_TRANSFORMER`, reads bronze and production but can only build in `CDEBITE_CI`.

## Contracts and tests

Every gold model has an enforced contract (column names, data types, `not_null`
constraints) in its YAML; `macros/contracts.sql` casts the final select to those types.
Failing test rows land in `<schema>_TEST_FAILURES`, one table per test.

`uv run dbt docs generate && uv run dbt docs serve` shows the docs site with lineage.

### What the tests check

228 data tests run with every build: 222 come from YAML (unique, not null, accepted values, relationships, ranges), and 6 are SQL files in `tests/singular/`, for things one column can't tell me:

| Test | What it catches | If it fails |
|---|---|---|
| `assert_gold_money_matches_silver` | A join that lost or doubled money: totals in gold must equal silver to the cent | Stops |
| `assert_every_order_finds_its_contract` | An order with no contract, whose commission would quietly be 0 | Stops |
| `assert_order_items_add_up_to_subtotal` | Items that don't add up to the order | Stops |
| `assert_one_successful_payment_per_order` | An order paid twice | Stops |
| `assert_one_current_version_per_restaurant` | A restaurant with two "current" rows, or none | Stops |
| `assert_contract_names_match_restaurants` | A wrong restaurant ID typed into the contracts sheet | Warns |

"Stops" means the task goes red, and models that depend on the tested one aren't built.

The 6 unit tests are different. They give a model a few made-up rows and compare what comes out, so they check my logic and not the data.

## Why every table is rebuilt

Silver and gold are plain tables: each run builds them again from bronze, which holds everything that ever arrived. The whole build takes a few minutes, because there are about 30 MB of data.

That keeps the SQL short. A late file, a corrected row or a row deleted from a sheet all come out right with no special handling, because nothing is carried over from yesterday's table.

An incremental model (only process what changed, then merge it in) would be faster on much bigger data, and it needs extra code to work out what changed. I'd switch `fct_app_events` and `fct_deliveries` first, once a rebuild takes longer than I want to wait.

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
| Reads | `CDEBITE_RAW.BRONZE` from [pipeline/load.py](../pipeline/README.md#loadpy) | Every source table as it arrived |
| Reads | [pipeline/sources.yml](../pipeline/README.md#sourcesyml) names | Source names in `_bronze__sources.yml` match |
| Writes | `CDEBITE_PROD.SILVER`, `GOLD`, `TEST_FAILURES` | Tables, failing rows |
| Started by | [airflow/](../airflow/README.md) through Cosmos | `dbt build` once, a task per model and test |
| Built in | [docker/](../docker/README.md) | `/opt/dbt-venv`, packages and manifest baked in |
| Checked by | [.github/workflows/dbt.yml](../.github/workflows/README.md) | `dbt-pr-build` on every pull request |
| Read by | Analysts and reporting tools | Gold only, as the read-only `REPORTER` role |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| A test task failed | The data broke a rule | `select * from cdebite_prod.test_failures.<test>` | Fix the data or the rule; facts after it kept yesterday's version |
| A model failed: contract error | A column's type or name changed | Task log names the column | Change the model or the contract in its YAML |
| `check_freshness` failed | A full-copy source didn't load today | `dbt source freshness` output | Clear the source's load task, then freshness |
| Times off by hours | A bare timestamp literal took the session time zone | Look for `'...'::timestamp_tz` in the model | Use the `beginning_of_time()` / `end_of_time()` macros |
| `dbt_project.yml` red in VS Code | dbt Power User uses the wrong Python | Bottom bar shows the interpreter | Pick `dbt/.venv/bin/python` |
