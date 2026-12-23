# cde_bite

I built the data platform for **CDEBite**, a food delivery company, as my Core Data Engineers
capstone (Cohort 3).

<p align="center"><img src="docs/diagrams/gif/hero.gif" alt="Dev on my laptop, CI in GitHub Actions and production in AWS and Snowflake, and what runs in each" width="100%"></p>

<p align="center">
  <img src="https://img.shields.io/badge/AWS-Frankfurt-FF9900?style=for-the-badge" alt="AWS">
  <img src="https://img.shields.io/badge/Snowflake-29B5E8?style=for-the-badge&logo=snowflake&logoColor=white" alt="Snowflake">
  <img src="https://img.shields.io/badge/dbt-FF694B?style=for-the-badge" alt="dbt">
  <img src="https://img.shields.io/badge/Airflow-017CEE?style=for-the-badge&logo=apacheairflow&logoColor=white" alt="Airflow">
  <img src="https://img.shields.io/badge/dlt-0F766E?style=for-the-badge" alt="dlt">
  <img src="https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white" alt="Docker">
  <img src="https://img.shields.io/badge/Terraform-844FBA?style=for-the-badge&logo=terraform&logoColor=white" alt="Terraform">
  <img src="https://img.shields.io/badge/GitHub_Actions-2088FF?style=for-the-badge&logo=githubactions&logoColor=white" alt="GitHub Actions">
  <img src="https://img.shields.io/badge/Python-3776AB?style=for-the-badge&logo=python&logoColor=white" alt="Python">
  <img src="https://img.shields.io/badge/Slack-4A154B?style=for-the-badge" alt="Slack">
</p>

| 3 sources, 12 tables | 163 Airflow tasks | about 4 min | 243 data tests | about 6 USD a month |
|:---:|:---:|:---:|:---:|:---:|
| Supabase, an S3 bucket, Google Sheets | one per table step and dbt model or test | a nightly run in production (about 8 min on my laptop) | plus 6 unit tests; every gold table has an enforced contract | with the server switched off; 15 USD budget with alerts |

Every night, with nobody touching it, it copies CDEBite's data out of the three places it
lives, checks it, cleans it, and turns it into a set of tables that answer business questions:
how many orders, how much money, how fast the deliveries were, which promotions worked. When
anything goes wrong it tells me in Slack, and it costs about 6 USD a month while it's switched
off.

Quick links: [the whole platform in one picture](#the-whole-platform-in-one-picture) ·
[proof it runs](#proof-it-runs) · [map of the repo](#map-of-the-repo) ·
[data catalog](#data-catalog-every-database-schema-and-table) · [run it and test it](#run-it-and-test-it-for-graders) ·
[when something breaks](#when-something-breaks)

This page is the whole project in one place. It is written so that someone who has never
written code can follow every part, and so that I can come back in two years, see which part
is broken, and know what to do. Each section has a picture, says what the part does in plain
words, how I built it, how it connects to the others, and which folder to open for more.

## Contents

1. [The problem, in plain words](#the-problem-in-plain-words)
2. [Words I use on this page](#words-i-use-on-this-page)
3. [The whole platform in one picture](#the-whole-platform-in-one-picture)
4. [Proof it runs](#proof-it-runs)
5. [Map of the repo](#map-of-the-repo)
6. [One night in the life of the data](#one-night-in-the-life-of-the-data)
7. The building blocks, in the order data flows through them
   - [Source registry: one list of every table](#source-registry-one-list-of-every-table)
   - [Extraction: copying from the sources](#extraction-copying-from-the-sources)
   - [Landing: the untouched copy](#landing-the-untouched-copy)
   - [Bronze: the first copy in Snowflake](#bronze-the-first-copy-in-snowflake)
   - [Silver and gold: cleaning and shaping with dbt](#silver-and-gold-cleaning-and-shaping-with-dbt)
   - [Data quality: where bad data is stopped](#data-quality-where-bad-data-is-stopped)
   - [Orchestration: Airflow runs it all](#orchestration-airflow-runs-it-all)
   - [Alerts and the run record](#alerts-and-the-run-record)
   - [The Docker image: one box that holds everything](#the-docker-image-one-box-that-holds-everything)
   - [The production server](#the-production-server)
   - [The network: nothing gets in](#the-network-nothing-gets-in)
   - [Security: who can sign in to what](#security-who-can-sign-in-to-what)
   - [Storage and encryption](#storage-and-encryption)
   - [Snowflake: databases, roles and users](#snowflake-databases-roles-and-users)
   - [Infrastructure as code: Terraform](#infrastructure-as-code-terraform)
   - [CI/CD: how a change reaches production](#cicd-how-a-change-reaches-production)
   - [Cost and guardrails](#cost-and-guardrails)
8. [Data catalog: every database, schema and table](#data-catalog-every-database-schema-and-table)
9. [How I proved it works: failure tests](#how-i-proved-it-works-failure-tests)
10. [Key decisions](#key-decisions)
11. [How I built it, in order](#how-i-built-it-in-order)
12. [Run it and test it (for graders)](#run-it-and-test-it-for-graders)
13. [When something breaks](#when-something-breaks)
14. [Scaling and further reading](#scaling-and-further-reading)

---

## The problem, in plain words

CDEBite's data lives in three places that I don't own and can only read:

| Source | What it is | What it holds | How much |
|---|---|---|---|
| **Supabase** | The company's app database (Postgres) | Users, restaurants, orders, order items, payments, couriers | About 74,000 rows in 6 tables |
| **An S3 bucket the bootcamp owns** | Files in Amazon's cloud storage, in Parquet format | App events (what people tap in the app) and courier GPS pings | About 157,000 rows in 62 files |
| **Four Google Sheets** | Spreadsheets the business keeps by hand | Marketing promos, restaurant commission contracts, courier shifts and incentives, refunds and disputes | About 4,400 rows |

Nobody can answer a simple question like "how much did CDEBite earn per delivered order last week?"
without stitching all three together by hand. My platform does that stitching every night,
checks it, and keeps the result in one place (Snowflake), shaped so that a question like that
is one short query.

Before writing any pipeline code I profiled every source (row counts, keys, duplicates, how
each table changes over time, what is missing). The findings drove every later choice and are
written up in [docs/source-profile.md](docs/source-profile.md).

## Words I use on this page

Every other technical word is in the [glossary](docs/glossary.md).

| Word | Meaning |
|---|---|
| **Pipeline** | The chain of steps that moves data from the sources to the finished tables |
| **AWS** | Amazon Web Services, the cloud where my servers, storage and network live. Everything is in Frankfurt (`eu-central-1`) |
| **S3** | Amazon's file storage. A "bucket" is one named storage area |
| **Parquet** | A compact file format for tables of data |
| **Snowflake** | A cloud database built for analysis. It's where the data is cleaned and kept |
| **Bronze, silver, gold** | The three layers inside Snowflake: an exact copy, a cleaned version, and tables shaped for business questions |
| **dlt** | A Python tool that copies data from a source into files |
| **dbt** | A tool that turns SQL files into tables, in the right order, and tests them |
| **Airflow** | A scheduler: it starts every step at the right time, in the right order, retries failures and records what happened |
| **DAG** | Airflow's name for one workflow: a set of tasks and the order they run in |
| **Docker image** | A sealed box that holds a program and everything it needs, so it runs the same on any machine |
| **Terraform** | A tool where I describe cloud resources in text files, and it creates them to match. Also called "infrastructure as code" |
| **CI/CD** | Automatic checks on every change (CI) and automatic delivery of approved changes (CD). Mine runs in GitHub Actions |
| **VPC, subnet** | A private network in AWS, and a slice of it |
| **NAT gateway** | The one door my private network uses to reach the internet, always from the same address |
| **IAM role** | A set of permissions in AWS that a person or program can use for a short time, instead of a password |
| **Spot instance** | A server rented from AWS's spare capacity at a big discount, which AWS can take back with two minutes' notice |

## The whole platform in one picture

<p align="center"><img src="docs/diagrams/gif/big_picture.gif" alt="The whole platform" width="100%"></p>

This is production, the way it really runs in my AWS account and in Snowflake. How to read it
(left to right: sources, my AWS account, Snowflake; the numbers on the arrows follow the order of
a run):

- **Blue moving arrows carry data.** Grey arrows are commands and releases, purple arrows are
  sign-ins and secrets, green arrows are alerts.
- **1, extract.** dlt, running on my Airflow server, reads each source and takes only what is
  new since the last run. It reaches the sources through the NAT gateway.
- **2, write.** It writes what it read as Parquet files into my landing bucket, through the S3
  gateway endpoint, so that traffic never leaves AWS. Nothing in landing is ever changed or
  deleted, so I can always go back to exactly what a source sent.
- **3, load.** Snowflake copies each new file into a bronze table in `CDEBITE_RAW`. Each file
  loads once, ever, and every run and file is recorded in `AUDIT`.
- **4, transform.** dbt builds silver and gold in `CDEBITE_PROD`, testing as it goes.
- **5, alert.** Every failure, and the summary of every run, goes to Slack.
- **Analysts** query gold through a read-only role. They can't see raw or personal data.
- **The dashed orange box is my private network (VPC).** It has two private subnets and no
  public one, so nothing on the internet can open a connection in. The server lives in subnet
  A, inside an Auto Scaling group that keeps one Spot server running while the runtime is on
  and none while it's off. Its Airflow history sits on a separate EBS disk that is reattached
  every time a new server starts. Subnet B is empty, ready for anything that needs a second zone.
- **The NAT gateway and its Elastic IP** are the one way out, from one fixed address. That
  address is the only one Snowflake accepts for my pipeline's login. Flow logs record every
  connection.
- **Below the network** sit the services the server uses: the landing and ops buckets, ECR
  (where the server pulls my image from at every boot), Parameter Store (the source passwords,
  read at run time and never written to disk) and the KMS key that encrypts all of them.
- **GitHub Actions** signs in with OIDC, applies Terraform after my approval and pushes the
  image to ECR. No keys are stored anywhere.

Where each part runs, as in the picture at the top of this page:

| | Dev: my laptop | CI: GitHub Actions | Production: AWS + Snowflake |
|---|---|---|---|
| Airflow | Docker Compose, same image | Not run; the image check loads the DAG with no errors | The Spot server, every night at 02:00 |
| dbt | `CDEBITE_DEV.DBT_TOSIN` | `CDEBITE_CI.PR_<number>`, only what changed, dropped after | `CDEBITE_PROD` |
| Python and tests | pre-commit and pytest before every commit | Every hook on every file, pytest, secret scan | Runs inside the image |
| Terraform | bootstrap, ci, github, google, by hand | Plans every PR, applies aws and snowflake after my approval | What the applies built |
| Docker image | Built locally to try | Built for amd64 and arm64, pushed to ECR and Docker Hub | Pulled from ECR at boot |
| Sign-in | `aws sso login` | OIDC, no stored keys | Instance role, no stored keys |

Every part outside the code (network, storage, permissions, Snowflake, the server, even the
GitHub settings) is written as Terraform, so the whole platform can be rebuilt from this repo.
[docs/architecture.md](docs/architecture.md) walks through the same layers with every picture
inline.

## Proof it runs

Real screenshots from my accounts, not mock-ups. The red runs and red alerts are failure tests
I ran on purpose (see [failure tests](#how-i-proved-it-works-failure-tests)); everything else
is the platform doing its normal job.

**The Airflow DAG,** one run with every group green: the three source groups, the freshness
check, 72 dbt tasks and the run record at the end.

<p align="center"><img src="docs/screenshots/airflow_graph.png" alt="Airflow graph view of cdebite_daily: start_run, the supabase, sheets and bootcamp_s3 groups, check_freshness, dbt and finish_run, all green" width="100%"></p>

**Every run at a glance:** 163 tasks, scheduled at 02:00 every day. The red column is a
failure test.

<p align="center"><img src="docs/screenshots/airflow_runs.png" alt="Airflow run grid for cdebite_daily with 163 tasks" width="100%"></p>

**Slack:** a red alert names the exact task and error, then the run summary; green summaries
for normal runs; the server saying it is stopping (database backed up) and starting again.
I hid the server and disk ids.

<p align="center"><img src="docs/screenshots/slack_alerts.png" alt="Slack channel with task failure alerts, red and green run summaries and server notices" width="90%"></p>

**The run record in Snowflake** (`CDEBITE_RAW.AUDIT.PIPELINE_RUNS`): 12 runs. All 8 normal
runs succeeded; the 4 failed ones are the failure tests (`drill_*` and `check_..._drill`).

<p align="center"><img src="docs/screenshots/snowflake_pipeline_runs.png" alt="PIPELINE_RUNS table in Snowflake with 12 runs, 8 successful and 4 failed drills" width="100%"></p>

**Gold in Snowflake:** the 14 star-schema tables, each with its description from dbt, all
owned by the TRANSFORMER role.

<p align="center"><img src="docs/screenshots/snowflake_gold.png" alt="Snowflake catalog explorer showing the 14 gold tables with descriptions" width="90%"></p>

## Map of the repo

The whole repo at a glance. Each folder is listed in the order data flows through it, then
the infrastructure, then the docs.

```text
cde_bite/
├── pipeline/                 the Python that moves data (runs inside the image)
│   ├── sources.yml           the one list of every source table
│   ├── extract/              dlt pipelines: Supabase, bootcamp S3, Google Sheets -> landing
│   ├── load/                 the bronze loader: COPY INTO from landing, one record per file
│   └── orchestration/        what each Airflow task calls, the run audit, Slack alerts
├── dbt/                      silver and gold in Snowflake
│   ├── models/silver/        staging (stg_*) and intermediate (int_*) tables
│   ├── models/gold/          the star schema: facts and dimensions
│   ├── tests/  macros/       my own tests and helpers
│   └── profiles.yml          dev, ci and prod targets
├── airflow/dags/             the daily DAG: cdebite_daily.py
├── docker/                   the image (Dockerfile) and Docker Compose for laptop and server
├── infra/                    Terraform: every cloud resource
│   ├── bootstrap/            the state bucket (applied once, from my laptop)
│   ├── ci/  github/  google/ CI's AWS roles, the repo's settings, the Sheets reader (laptop)
│   ├── aws/                  the production AWS root (applied by CI)
│   ├── modules/              account, network, storage, iam, host, private_bucket
│   ├── snowflake/            warehouse, databases, roles, users, stage (applied by CI)
│   ├── slack/                the Slack app manifest
│   └── runtime.json          the on and off switch for the server
├── .github/
│   ├── workflows/            quality, dbt, terraform and image pipelines
│   └── scripts/              helpers those workflows call
├── scripts/                  Airflow on my laptop, reaching the server, loading secrets
├── tests/                    pytest for extract, load and orchestration, no cloud needed
├── docs/                     the deeper pages, and diagrams/ with every picture's source
├── pyproject.toml  uv.lock   Python dependencies, pinned
└── .pre-commit-config.yaml   every check that runs before a commit and in CI
```

Every folder has its own README with a picture, what's inside, how it connects to the rest and
a "When it breaks" table.

| Folder | What lives there |
|---|---|
| [`pipeline/sources.yml`](pipeline/sources.md) | The single list of every source table |
| [`pipeline/extract/`](pipeline/extract/README.md) | dlt pipelines: Supabase, the bootcamp S3 bucket and Google Sheets into landing |
| [`pipeline/load/`](pipeline/load/README.md) | The bronze loader: `COPY INTO` from landing, with a record of every file |
| [`pipeline/orchestration/`](pipeline/orchestration/README.md) | How Airflow starts each step, the run audit and Slack alerts |
| [`dbt/`](dbt/README.md) | The dbt project: silver cleaning, the gold star schema, tests and contracts |
| [`airflow/`](airflow/README.md) | The daily DAG |
| [`docker/`](docker/README.md) | The image and Docker Compose |
| [`infra/`](infra/README.md) | Terraform for AWS, Snowflake, GitHub and Google |
| [`infra/modules/`](infra/README.md) | The five AWS modules: [account](infra/modules/account/README.md), [network](infra/modules/network/README.md), [storage](infra/modules/storage/README.md), [iam](infra/modules/iam/README.md), [host](infra/modules/host/README.md) |
| [`infra/slack/`](infra/slack/README.md) | The Slack app, as a manifest |
| [`.github/`](.github/workflows/README.md) | CI/CD workflows, their helper scripts and the pull request template |
| [`scripts/`](scripts/README.md) | Helpers: Airflow on my laptop, reaching the production server, loading secrets |
| [`tests/`](tests/README.md) | Python tests for extract, load and orchestration, on fakes (no cloud needed) |
| [`docs/`](docs/README.md) | Architecture, networking, security, CI/CD, operations, troubleshooting, data model, decisions, glossary |
| [`docs/diagrams/`](docs/diagrams/README.md) | Every diagram's source, the rendered PNG, SVG and GIF, and the renderer |

## One night in the life of the data

<p align="center"><img src="docs/diagrams/gif/daily_run.gif" alt="One daily run: start, extract and load per table, freshness check, dbt, finish and Slack" width="100%"></p>

1. **02:00 Lisbon time.** Airflow starts the run called `cdebite_daily`.
2. **`start_run`** writes a row in `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` saying a run started.
3. **For each of the 12 source tables:** `extract` copies new rows into landing; `new_rows`
   looks at what landed; if there is something (or the table is copied whole every day), `load`
   copies it into bronze, otherwise `nothing_new` records that there was nothing to do. The
   three sources run side by side; the tables of one source run one after another.
4. **`check_freshness`** makes sure the daily sources really are from today. If one is stale,
   the run stops here, so gold is never rebuilt on old data.
5. **dbt** builds silver, then gold, as one task per model and one per test, so a failure points
   at exactly one table.
6. **`finish_run`** writes the result to the audit row (status, rows, files, failed tasks) and
   posts the summary to Slack. It runs even when something earlier failed.

A full run on the production server takes about 3 minutes. Running it twice on the same day
changes nothing in gold: every step is safe to repeat.

---

## The building blocks

Each block below follows the same pattern: a picture, what it does, how I built it, what it
connects to, and the folder that goes deeper. Every folder README also has a **When it breaks**
table (symptom, likely cause, how to confirm, fix).

### Source registry: one list of every table

<p align="center"><img src="docs/diagrams/gif/source_registry.gif" alt="sources.yml and the parts of the repo that read it" width="100%"></p>

**What it does.** [`pipeline/sources.yml`](pipeline/sources.yml) lists every source table
once: its name, the column that makes a row unique (its key), and how it loads. There are three
ways to load:

| Load type | Plain words | Used for |
|---|---|---|
| `incremental` | Bring only rows whose "last changed" column moved past the highest value I saw last time | Users, restaurants, orders, order items, payments |
| `full_refresh_append` | Copy the whole table every run, and keep each copy next to the earlier ones | Couriers and the four sheets (small, with no reliable "last changed" column) |
| `new_files` | Bring only files newer than the newest one I saw last time | App events, GPS pings |

**How I built it.** One YAML file, plus a set of rules in Python (`pipeline/extract/registry.py`)
that check it. Pre-commit and CI run the rules on every change, so a typo fails the pull request
instead of the 02:00 run.

**Connects to.** The extract pipelines, the bronze loader, the Airflow DAG and dbt's source list
all read it. Adding a table here adds its extract, load and Airflow tasks with no other change.

**More:** [pipeline/sources.md](pipeline/sources.md).

### Extraction: copying from the sources

<p align="center"><img src="docs/diagrams/gif/extraction.gif" alt="How dlt reads each source and writes Parquet to landing" width="90%"></p>

**What it does.** Three [dlt](https://dlthub.com/docs/intro) pipelines, one per source, read
what is new and write it as Parquet files to my landing bucket.

| Source | How it reads | What counts as new |
|---|---|---|
| Supabase Postgres (6 tables) | A database connection on port 5432, through the NAT gateway | Rows whose `updated_at` (or `created_at`) moved past last run's highest value; couriers copied whole |
| Bootcamp S3 bucket (2 tables) | The bootcamp's access key, through my free S3 endpoint | Files modified after last run's newest file |
| Google Sheets (4 sheets) | My read-only Google service account, through the NAT gateway | Everything, every run |

**How I built it.** Python with dlt, in [`pipeline/extract/`](pipeline/extract/README.md).
dlt keeps its bookmarks ("state", the highest value it has seen) in the landing bucket next to
the data, so a brand-new server carries on exactly where the last one stopped. Passwords come
from AWS Parameter Store at run time and stay in memory. Every row gets two extra columns that
say which load it came from (`_dlt_load_id`, `_dlt_id`).

**Connects to.** Reads the registry; reads secrets from Parameter Store; writes to landing;
Airflow starts one extract task per table.

**More:** [pipeline/extract/README.md](pipeline/extract/README.md).

### Landing: the untouched copy

<p align="center"><img src="docs/diagrams/png/landing_layout.png" alt="Inside the landing bucket" width="100%"></p>

**What it does.** Landing is an S3 bucket that keeps exactly what each source sent, forever.
Files sit in folders by source, table and the date they arrived (UTC):
`<source>/<table>/YYYY/MM/DD/<load id>.<file id>.parquet`.

**How I built it.** Terraform in [`infra/modules/storage`](infra/modules/storage/README.md).
The pipeline may add files but has no permission to delete or change one, and the bucket itself
refuses deletes from anyone but my admin role. Versioning keeps any overwritten file for 90 days.
Everything is encrypted with my own key.

**Connects to.** Written by extraction; read by Snowflake for bronze. If anything downstream
goes wrong, I can rebuild everything from landing.

**More:** [infra/modules/storage/README.md](infra/modules/storage/README.md).

### Bronze: the first copy in Snowflake

<p align="center"><img src="docs/diagrams/gif/bronze_load.gif" alt="From a landing file to a bronze row" width="80%"></p>

**What it does.** For each table, my loader asks Snowflake to run
[`COPY INTO`](https://docs.snowflake.com/en/sql-reference/sql/copy-into-table). Snowflake reads
the new files from landing itself and appends their rows to
`CDEBITE_RAW.BRONZE.<SOURCE>__<TABLE>`, adding the file name, the row number in the file and the
load time to every row.

**How I built it.** Python in [`pipeline/load/`](pipeline/load/README.md). Snowflake reaches
the bucket through an AWS role that it may use only with my secret external ID, and only to
read landing. Snowflake remembers every file it has loaded, so a retry never duplicates rows. A
file it can't read is skipped, recorded as `LOAD_FAILED` in `CDEBITE_RAW.AUDIT.FILE_LOADS`, and
tried again on the next run. A new column in a source appears in bronze with no code change.

**Connects to.** Reads landing; writes bronze and the file audit; Airflow starts one load task
per table.

**More:** [pipeline/load/README.md](pipeline/load/README.md).

### Silver and gold: cleaning and shaping with dbt

<p align="center"><img src="docs/diagrams/gif/dbt_layers.gif" alt="Bronze to silver to gold" width="80%"></p>

**What it does.** [dbt](https://docs.getdbt.com/docs/introduction) turns SQL files into tables
inside Snowflake, in dependency order, and tests them.

- **Silver** (`CDEBITE_PROD.SILVER`, always tables). 12 staging models clean each bronze table:
  names, types, trimmed text, fixed codes, every version kept. 14 intermediate models pick the
  current version of each row, remove repeats, keep history where it matters (restaurants and
  their commission contracts) and work out each courier's cost per order.
- **Gold** (`CDEBITE_PROD.GOLD`). A star schema: 7 fact tables, one per business event (order,
  order item, payment, app event, delivery, courier shift, refund), around 7 shared dimensions
  that describe them (date, city, user, restaurant, contract, courier, promotion). Facts only
  process what changed since the last run. No names, emails or phone numbers reach gold.

<p align="center"><img src="docs/diagrams/png/gold_star_schema.png" alt="The gold star schema" width="100%"></p>

**How I built it.** I designed the model first (a bus matrix of business events against the
dimensions they share, then this diagram) and only then wrote SQL. The dbt project is in
[`dbt/`](dbt/README.md), with its own Python environment. Every gold model has an enforced
contract: its column names and types are written down, and a change that breaks them stops the
build instead of surprising whoever reads the table.

**Connects to.** Reads bronze; Airflow runs one task per model and per test; every pull request
builds the changed models on real data in a throwaway schema.

**More:** [dbt/README.md](dbt/README.md), [docs/data-model.md](docs/data-model.md) (every rule,
every table, every column).

### Data quality: where bad data is stopped

<p align="center"><img src="docs/diagrams/gif/data_quality.gif" alt="Where bad data is caught and what happens to it" width="100%"></p>

| What can go wrong | What catches it | What happens |
|---|---|---|
| A landing file can't be read | `COPY INTO` with "skip file" | The file is skipped and recorded as `LOAD_FAILED`, then retried next run |
| A source stopped updating | `check_freshness` (dbt source freshness) | The run stops before gold, so gold keeps yesterday's good version |
| Bad values (missing keys, duplicates, wrong codes, money that doesn't add up) | dbt tests on silver and gold, plus 7 custom checks and unit tests | The failing rows are saved in `CDEBITE_PROD.TEST_FAILURES`; only the models that depend on the failed one wait |
| A gold column changes type or goes missing | dbt contracts | That model isn't built |

Every one of these ends in a Slack alert. [Elementary](https://docs.elementary-data.com/), a dbt
package, also records every run and test result, and makes an HTML report from them.

**More:** [dbt/README.md](dbt/README.md#contracts-tests-and-elementary).

### Orchestration: Airflow runs it all

<p align="center"><img src="docs/diagrams/gif/daily_dag.gif" alt="The daily DAG" width="100%"></p>

**What it does.** [Airflow](https://airflow.apache.org/docs/apache-airflow/stable/index.html)
3.4 runs the DAG `cdebite_daily` at 02:00 Lisbon: 163 tasks, an extract, a branch and a load per
table, a freshness check, then a task per dbt model and test (drawn by
[Cosmos](https://astronomer.github.io/astronomer-cosmos/)). Each source has a "pool" of one
slot, so its tables run one at a time and never fight over dlt's bookmarks. Only one run at a
time is allowed.

**How I built it.** One Python file, [`airflow/dags/cdebite_daily.py`](airflow/dags/cdebite_daily.py).
Airflow only orchestrates: it never does the data work itself. Every task starts a separate
program in its own Python environment and reads back one line of JSON:

<p align="center"><img src="docs/diagrams/gif/task_runner.gif" alt="How one Airflow task runs a piece of the pipeline" width="85%"></p>

That keeps Airflow's libraries and the pipeline's libraries from fighting, and lets me run any
step by hand with the same command Airflow uses.

**Connects to.** Reads the registry to draw its tasks; starts extract, load, dbt and the
audit; runs inside the Docker image on the production server or my laptop.

**More:** [airflow/README.md](airflow/README.md),
[pipeline/orchestration/README.md](pipeline/orchestration/README.md).

### Alerts and the run record

<p align="center"><img src="docs/diagrams/gif/retries_and_alerts.gif" alt="What happens when a task fails" width="95%"></p>

**What it does.** A failed task retries (extract and load twice, 2 then 4 minutes apart). Only
when its retries run out does Slack get a red message with the task, the attempt, the error and
a link to the log. The run summary (green or red, rows, files, failed tasks) always goes out.

| Signal | Where I see it |
|---|---|
| A task failed after its retries | Slack: task, run, error, log link |
| A run finished | Slack: green or red summary |
| Every run, kept | `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` (one row per run), `AUDIT.FILE_LOADS` (one row per file) |
| A data test found bad rows | `CDEBITE_PROD.TEST_FAILURES.<test>` |
| The server started, is stopping, failed to boot, or got a Spot notice | Slack: "Airflow host i-...: ..." |
| Spend heading past 15 USD a month | Email from AWS Budgets |

**How I built it.** [`pipeline/orchestration/`](pipeline/orchestration/README.md) holds the
audit and the Slack messages. The Slack webhook is a secret in Parameter Store; the Slack app
itself is a manifest in [`infra/slack/`](infra/slack/README.md). Posting to Slack can never
break the pipeline: a Slack problem is logged and ignored.

**More:** [docs/operations.md](docs/operations.md).

### The Docker image: one box that holds everything

<p align="center"><img src="docs/diagrams/png/image_layout.png" alt="Inside the image" width="70%"></p>

**What it does.** One Docker image carries Airflow, my pipeline and dbt, each in its own Python
environment so their libraries never clash. [Docker Compose](https://docs.docker.com/compose/)
starts five containers from it: Postgres (Airflow's own database) and four Airflow services.
No secret is ever inside the image.

<p align="center"><img src="docs/diagrams/gif/image_release.gif" alt="How an image is built and released" width="60%"></p>

**How I built it.** [`docker/Dockerfile`](docker/README.md) on the official Airflow 3.4.1
image. GitHub Actions builds it on every merge, for both Intel/AMD (`amd64`) and ARM (`arm64`)
machines, checks it, and publishes the same image to Amazon ECR (private, for my server) and
Docker Hub (public, for anyone) as
[`tbrown98/cde_bite`](https://hub.docker.com/r/tbrown98/cde_bite). Its tag is the commit it was
built from, and every run records that tag, so each run traces back to the exact code it ran.

<p align="center"><img src="docs/diagrams/png/where_it_runs.png" alt="The same image runs on my laptop, on the production server and on any machine" width="70%"></p>

**Connects to.** Built from `docker/`, `airflow/`, `pipeline/` and `dbt/`; run by the
production server, by my laptop (`scripts/airflow-local.sh`) and by anyone with Docker.

**More:** [docker/README.md](docker/README.md),
[docs/run-the-published-image.md](docs/run-the-published-image.md).

### The production server

<p align="center"><img src="docs/diagrams/gif/host_lifecycle.gif" alt="The server's life: boot, run, stop, replace" width="100%"></p>

**What it does.** Production is one EC2 server (2 vCPUs, 8 GiB, ARM) in an Auto Scaling group of
one, on Spot. If AWS takes the server back, the group starts a new one, which re-attaches the
same data disk, so Airflow's whole history survives. On every stop, and every day at 05:00 UTC,
it backs Airflow's database up to S3.

**How I built it.** Terraform in [`infra/modules/host`](infra/modules/host/README.md). At boot,
a script installs Docker, attaches and mounts the data disk (formatting it only if it's blank),
signs in to ECR, pulls the release image, unpacks its Compose files and starts Airflow. The
release is one line in [`infra/aws/terraform.tfvars`](infra/aws/terraform.tfvars)
(`image_tag`). The server exists only while the runtime switch
[`infra/runtime.json`](infra/runtime.json) is on, so it costs nothing between runs.

<p align="center"><img src="docs/diagrams/gif/reaching_the_host.gif" alt="How I reach the server with no open port" width="50%"></p>

I reach it with `bash scripts/airflow-host.sh` (status, Airflow UI through a tunnel, logs,
backup, replace) over AWS Systems Manager: no SSH key, no open port, no public address.

**More:** [infra/modules/host/README.md](infra/modules/host/README.md),
[scripts/README.md](scripts/README.md).

### The network: nothing gets in

<p align="center"><img src="docs/diagrams/gif/private_network.gif" alt="The private network" width="100%"></p>

**What it does.** The server lives in a private network (VPC `10.20.0.0/16`, Frankfurt). It has
no public address, and no rule lets anything on the internet open a connection to it. It reaches
out only through the NAT gateway, from one fixed address (an Elastic IP), on ports 443 and 5432
only. Traffic to S3 uses a free gateway endpoint and never leaves AWS. Two flow logs record every
connection.

<p align="center"><img src="docs/diagrams/gif/allowlists.gif" alt="Who trusts my fixed IP" width="80%"></p>

That fixed address is what makes allowlisting possible: Snowflake accepts the pipeline's login
only from it.

**How I built it.** Terraform in [`infra/modules/network`](infra/modules/network/README.md).
There are no public subnets at all. The NAT gateway (the only part that costs money by the hour)
is created and destroyed by the runtime switch; the address is kept, so the allowlist never
changes.

**More:** [docs/networking.md](docs/networking.md),
[infra/modules/network/README.md](infra/modules/network/README.md).

### Security: who can sign in to what

<p align="center"><img src="docs/diagrams/gif/sign_in_map.gif" alt="Every sign-in in the project" width="85%"></p>

**What it does.** No password or key for my own systems exists anywhere: not in the repo, not in
GitHub, not on the server.

- I sign in to AWS through AWS Identity Center, with MFA, for 4 hours at a time.
- GitHub Actions gets a token from GitHub for each job and trades it for a one-hour AWS role,
  which trusts only this exact repository.
- The server uses its own AWS role, handed to it by AWS.
- Snowflake trusts all three through workload identity: it checks an AWS-signed request
  instead of a password.
- Only the outside services' secrets (Supabase, the bootcamp key, Google, Slack) exist, and they
  sit in Parameter Store, encrypted with my own key.

<p align="center"><img src="docs/diagrams/png/aws_roles.png" alt="Every AWS role and the boundary that caps it" width="70%"></p>

**How I built it.** Every role can do its one job and nothing else, and a permission boundary
caps what any role could ever be given, even by mistake. CI's roles are in
[`infra/ci`](infra/ci/README.md); the server's and Snowflake's roles are in
[`infra/modules/iam`](infra/modules/iam/README.md). Account-wide guardrails (no public buckets,
every disk encrypted, a scanner for anything shared outside the account) are in
[`infra/modules/account`](infra/modules/account/README.md).

**More:** [docs/security.md](docs/security.md).

### Storage and encryption

<p align="center"><img src="docs/diagrams/png/storage_and_keys.png" alt="Buckets, disk, registry, secrets and the one key" width="55%"></p>

| What | Holds | Kept |
|---|---|---|
| Landing bucket | Every source file exactly as it arrived | Forever; overwritten versions 90 days |
| Ops bucket | Backups of Airflow's database | 30 days |
| Flow logs bucket | Every network connection | 30 days |
| ECR repository | Release images | The 20 newest |
| Data disk (10 GiB) | Airflow's database while the server runs | Survives the server |
| Parameter Store | The outside services' secrets | Until I change them |

All of it is encrypted with one key of my own (`alias/cdebite-data`), which rotates every year
and which only my admin role can disable or delete. Switching the runtime off leaves all of it
in place.

**More:** [infra/modules/storage/README.md](infra/modules/storage/README.md).

### Snowflake: databases, roles and users

<p align="center"><img src="docs/diagrams/png/snowflake_layout.png" alt="Databases, roles and users in Snowflake" width="100%"></p>

| Database | Schemas | What it's for |
|---|---|---|
| `CDEBITE_RAW` | `LANDING`, `BRONZE`, `AUDIT` | The link to the landing bucket, the bronze copies, the run and file records |
| `CDEBITE_PROD` | `SILVER`, `GOLD` | What the nightly run builds |
| `CDEBITE_DEV` | `DBT_<name>_*` | My own builds while I develop (throwaway) |
| `CDEBITE_CI` | `PR_<number>_*` | Builds for each pull request, dropped when it closes |
| `CDEBITE_ADMIN` | `NETWORK` | The rule that holds my fixed IP |

| Role | Who uses it | Can |
|---|---|---|
| `LOADER` | The pipeline's load tasks | Read landing, write bronze and audit |
| `TRANSFORMER` | dbt in production, me while developing | Read bronze, build silver and gold |
| `CI_TRANSFORMER` | dbt in pull requests | Read everything, write only in `CDEBITE_CI` |
| `REPORTER` | Analysts | Read gold and audit only |

One X-Small warehouse does all the work. It sleeps after 60 idle seconds, and a monthly cap of
30 credits stops it from running away.

**How I built it.** Terraform in [`infra/snowflake`](infra/snowflake/README.md). The few things
only Snowflake's top admin may do (the role Terraform runs as and the users that run Terraform)
are one SQL file, [`infra/snowflake/bootstrap/bootstrap.sql`](infra/snowflake/bootstrap/bootstrap.sql),
run once by hand.

**More:** [infra/snowflake/README.md](infra/snowflake/README.md).

### Infrastructure as code: Terraform

<p align="center"><img src="docs/diagrams/png/terraform_stacks.png" alt="Every Terraform root and what it reads" width="80%"></p>

**What it does.** Every cloud resource in the project is written as Terraform, in six roots.
Each root keeps its record of what it built (its "state") in one encrypted, versioned S3 bucket.

| Root | Builds | Who applies it |
|---|---|---|
| [`infra/bootstrap`](infra/bootstrap/README.md) | The state bucket and its key | Me, once |
| [`infra/ci`](infra/ci/README.md) | GitHub's sign-in to AWS, the CI roles and their boundaries | Me, from my laptop only |
| [`infra/github`](infra/github/README.md) | The repo's settings, its protection rules and secrets | Me, from my laptop only |
| [`infra/google`](infra/google/README.md) | The Google Cloud project and the Sheets reader account | Me, from my laptop only |
| [`infra/aws`](infra/aws/terraform.tf) | Everything I run in AWS, from five modules: account guardrails, network, storage, roles, the server | GitHub Actions, after my approval |
| [`infra/snowflake`](infra/snowflake/README.md) | Snowflake's warehouse, databases, roles, users, network policy and the link to landing | GitHub Actions, after my approval |

The four laptop-only roots hold the state store, CI's own permissions, or credentials CI must
never have.

**More:** [infra/README.md](infra/README.md).

### CI/CD: how a change reaches production

<p align="center"><img src="docs/diagrams/gif/commit_to_production.gif" alt="From a commit to production" width="55%"></p>

**What it does.** Nothing reaches the `main` branch except a pull request, squash-merged, whose
five required checks are green. Nothing reaches AWS or Snowflake until I approve the plan.

| Check | Fails when |
|---|---|
| `quality-gates` | Any of the code checks fails (below), a Python test fails, or the dbt project doesn't parse |
| `secret-scan` | Anything that looks like a password or key is anywhere in the repo's history |
| `terraform-plan` | Any Terraform root fails to plan. Each plan is posted on the pull request for me to read |
| `image-build` | The Docker image doesn't build or fails its checks |
| `dbt-pr-build` | A changed dbt model, or anything after it, fails to build or fails a test on real data |

The code checks run on my laptop before every commit too ([pre-commit](https://pre-commit.com/)):
file hygiene, gitleaks (secrets), ruff (Python), the registry rules, sqlfluff (SQL), shellcheck,
terraform fmt and validate, tflint, actionlint (workflows), Checkov (security), hadolint
(Dockerfile), and a check that every diagram matches its source.

After a merge, Terraform plans again and waits for my approval, then applies, and proves it is
applying exactly the plan I approved. Merges that change the image publish it. Every Monday a
job fails if anyone changed AWS by hand. The rules themselves live in
[`infra/github`](infra/github/README.md), so even the repo's settings are code.

**More:** [docs/ci-cd.md](docs/ci-cd.md), [.github/workflows/README.md](.github/workflows/README.md).

### Cost and guardrails

<p align="center"><img src="docs/diagrams/png/cost_guardrails.png" alt="What costs money and what stops it running away" width="70%"></p>

| What | Cost |
|---|---|
| Always on: fixed IP, encryption key, the server's data disk, S3 and ECR storage | About 5.75 USD a month |
| Only while the runtime is on: NAT gateway, the Spot server and its root disk | About 0.10 USD an hour |
| Snowflake | Per second while the warehouse runs; capped at 30 credits a month |

The runtime switch is one line in [`infra/runtime.json`](infra/runtime.json), changed through a
pull request like any other change. A 15 USD monthly budget emails me at 50 % and 80 % spent,
and as soon as the month's forecast goes over. Every resource is tagged by part (`Component`),
so the bill splits by network, storage, server and so on.

**More:** [infra/modules/account/README.md](infra/modules/account/README.md).

---

## Data catalog: every database, schema and table

Snowflake holds five databases, each with one job. Terraform creates the databases and
schemas ([infra/snowflake](infra/snowflake/README.md)); the loader and dbt create the tables.

| Database | Schema | What's in it | Who writes it |
|---|---|---|---|
| `CDEBITE_RAW` | `LANDING` | A stage (a window) over the landing bucket. No tables | Terraform |
| `CDEBITE_RAW` | `BRONZE` | 12 tables, one per source table, every row exactly as it arrived plus 3 load columns | The loader (`LOADER` role) |
| `CDEBITE_RAW` | `AUDIT` | `PIPELINE_RUNS` (one row per run) and `FILE_LOADS` (one row per landing file) | The loader and Airflow |
| `CDEBITE_PROD` | `SILVER` | 26 cleaned tables: 12 staging, 14 intermediate | dbt (`TRANSFORMER`) |
| `CDEBITE_PROD` | `GOLD` | The star schema: 7 facts, 7 dimensions, with contracts | dbt (`TRANSFORMER`) |
| `CDEBITE_PROD` | `TEST_FAILURES` | The rows that failed a dbt test, for checking | dbt |
| `CDEBITE_PROD` | `ELEMENTARY` | Results of every dbt run and test, for the Elementary report | dbt |
| `CDEBITE_DEV` | `DBT_<name>_*` | My own copy of silver and gold while I develop. Transient | dbt on my laptop |
| `CDEBITE_CI` | `PR_<number>_*` | A copy of what a pull request changed, dropped after. Transient | dbt in CI |
| `CDEBITE_ADMIN` | `NETWORK` | The network rule that holds my Elastic IP | Terraform |

**Bronze** (`CDEBITE_RAW.BRONZE`): every table is named `SOURCE__TABLE` and adds
`_LANDING_FILE`, `_LANDING_FILE_ROW` and `_LOADED_AT` to the source's own columns.

| Source | Bronze tables |
|---|---|
| Supabase | `SUPABASE__USERS`, `SUPABASE__RESTAURANTS`, `SUPABASE__ORDERS`, `SUPABASE__ORDER_ITEMS`, `SUPABASE__PAYMENTS`, `SUPABASE__COURIERS` |
| Bootcamp S3 | `BOOTCAMP_S3__APP_EVENTS`, `BOOTCAMP_S3__DRIVER_GPS_PINGS` |
| Google Sheets | `SHEETS__COURIER_SHIFTS_INCENTIVES`, `SHEETS__MARKETING_CAMPAIGNS_PROMOS`, `SHEETS__RESTUARANT_COMMISSION_CONTRACTS` (the sheet's own spelling), `SHEETS__SUPPORT_REFUNDS_DISPUTES` |

**Silver** (`CDEBITE_PROD.SILVER`): staging models (`stg_*`) clean one bronze table each and
keep every version; intermediate models (`int_*`) pick the latest version, remove repeats and
build history.

| Table | What it holds |
|---|---|
| `int_users__current` | Latest version of each user |
| `int_orders__current` | Latest version of each order |
| `int_order_items__current` | One row per order item |
| `int_payments__current` | Latest version of each payment attempt |
| `int_couriers__current` | Couriers from the newest full copy |
| `int_app_events__deduped` | One row per app event |
| `int_gps_pings__deduped` | One row per GPS ping, keeping the first one received |
| `int_courier_shifts__current` | Shifts from the newest copy of the sheet |
| `int_promotions__current` | Promo codes from the newest copy of the sheet |
| `int_restaurant_contracts__current` | Contracts from the newest copy of the sheet |
| `int_refunds__current` | Support tickets from the newest copy of the sheet |
| `int_restaurants__versions` | Restaurant history (SCD2), one row per version |
| `int_deliveries__from_pings` | One row per order with GPS pings |
| `int_orders__courier_cost` | Courier pay per delivered order, from minutes on the road and the shift's rate |

**Gold** (`CDEBITE_PROD.GOLD`): the tables analysts read. Facts hold events and money;
dimensions describe them.

| Table | What one row is |
|---|---|
| `fct_orders` | One order, with its status times, delays and money, including net contribution margin |
| `fct_order_items` | One order item line |
| `fct_payments` | One payment attempt (a failed attempt and its retry are two rows) |
| `fct_app_events` | One app event, with its funnel step (1 app opened to 5 order placed) |
| `fct_deliveries` | One delivered order with GPS pings: distance, timing, battery |
| `fct_courier_shifts` | One courier shift, with orders delivered and pay |
| `fct_refunds` | One support ticket |
| `dim_date` | One calendar day, 2026 and 2027 |
| `dim_city` | One city CDEBite operates in, one spelling across every source |
| `dim_users` | One customer, current state. No names, emails or phone numbers |
| `dim_restaurants` | One version of a restaurant (history kept) |
| `dim_restaurant_contracts` | One version of a commission contract (history kept) |
| `dim_couriers` | One courier, current state. No names or phone numbers |
| `dim_promotions` | One promo code and its campaign terms |

Every column, test and rule is in [docs/data-model.md](docs/data-model.md) and in the dbt
YAML next to each model ([dbt/](dbt/README.md)).

## How I proved it works: failure tests

Before I called production done, I broke it on purpose, one thing at a time, on the real
production server, and checked the reaction. All six passed.

| Test | What I broke | What had to happen (and did) |
|---|---|---|
| Stale data | Every load skipped, and the freshness limits cut to 1 minute | `check_freshness` failed, gold was never rebuilt on stale inputs, Slack got the alert |
| Bad credential | One extract signed in with a broken key | S3 refused it 3 times, then an alert; every other table still extracted and loaded |
| Failing dbt test | A test on silver returned rows | Only the two facts that depend on it kept yesterday's version; the rest of gold built; the failing rows were saved |
| Backfill | Nothing: I rebuilt a day the server never ran | Every gold table was identical, row for row (count and hash) |
| Server terminated | I killed the server, as a Spot interruption would | It backed up as it stopped, a new server attached the same disk, every past run was still there, Slack heard both |
| Backup restore | Nothing: I restored the newest backup | It restored into a throwaway database and matched the live one |

The details, and the recovery runbook for each kind of failure, are in
[docs/operations.md](docs/operations.md). One switch stays in the DAG for demos:
`fail_extract_of` fails one chosen extract at once, to show the alert end to end.

## Key decisions

The choices that shaped the platform. Every other one, with what I compared it with, is in
[docs/decisions.md](docs/decisions.md).

| Decision | I picked | I turned down | Why |
|---|---|---|---|
| Extraction | dlt, inside my image | Airbyte (self-hosted or Cloud) | One Python library instead of a second platform to host; graders can run it; data stays in my network |
| Production compute | One private Spot EC2 server in an Auto Scaling group of one | ECS Fargate, EKS, MWAA | Cheapest way to run one nightly batch; same Compose setup as my laptop; replaces itself |
| Warehouse | Snowflake, X-Small, Frankfurt | Redshift, Databricks | Per-second billing that sleeps when idle; workload identity, so no passwords |
| Processing | SQL in Snowflake with dbt | Spark | 30 MB of data; Spark would add a cluster for nothing |
| Airflow's database | Postgres on its own EBS disk, dumped to S3 daily | RDS | About 15 USD a month cheaper; the disk plus dumps cover recovery |
| Network | Private subnets only, regional NAT with one fixed IP | Public subnets, a NAT instance | Nothing can connect in; one IP to allowlist in Snowflake |
| Reaching the server | SSM Session Manager | SSH, a bastion | No open port, no key, every session logged |
| Sign-ins | Workload identity and GitHub OIDC | Keys, passwords | Nothing stored, nothing to leak or rotate |
| Silver | Always tables | Views | Cleaning happens once; everyone reads the same rows |
| Terraform delivery | GitHub Actions: plan on every PR, apply after my approval | Atlantis, Terraform Cloud | No server to run; the approval gate is built into GitHub |
| Cost | A runtime switch that destroys the NAT and the server | Leaving them on | The NAT alone costs about 38 USD a month if left on |

## How I built it, in order

I built it from the bottom up, so each layer stood on something already tested.

1. **Tools and accounts.** WSL2 on Windows, Docker, Terraform, uv, the AWS, GitHub and Google
   command lines. An AWS account with Identity Center sign-in and MFA, a Snowflake account in
   Frankfurt, a Google Cloud project, a Slack workspace, Docker Hub.
2. **Repo and quality gates.** The folder layout, pre-commit with every check, branch rules.
3. **State and GitHub as code.** The Terraform state bucket, then the repo's own settings.
4. **CI sign-in.** GitHub's short-lived sign-in to AWS, the CI roles and their boundaries, the
   approval gate.
5. **Private network.** VPC, private subnets, the NAT gateway with its fixed IP, flow logs.
6. **Storage, keys and roles.** My encryption key, landing and ops buckets, ECR, the data disk,
   the server's and Snowflake's roles.
7. **Snowflake.** Warehouse, databases, roles, users, network policy, the link to landing.
8. **Profiling the sources.** Notebooks against every source to choose load types, keys and
   history from real numbers ([docs/source-profile.md](docs/source-profile.md)).
9. **Extraction.** The registry and the three dlt pipelines into landing.
10. **Bronze.** The `COPY INTO` loader and the file audit.
11. **Silver and gold.** The data model first, then the dbt project.
12. **Data quality.** Contracts, tests, Elementary, the courier cost logic.
13. **Airflow.** The image, Docker Compose, the DAG, alerts and the run audit.
14. **Releases.** Publishing the image to ECR and Docker Hub, dbt builds on every pull request.
15. **Production.** The private Spot server, its boot script, backups, the runtime switch.
16. **Failure tests.** The six tests above, Spot notices, the budget.
17. **Docs and diagrams.** This page, every folder README, and 29 diagrams drawn from code.
18. **Slimming down.** Folding the build-time scripts away, one `pipeline/` folder, one
    Terraform root for AWS built from modules, then a fresh release run to prove nothing broke.

## Run it and test it (for graders)

There are three ways in, from five minutes with nothing but Docker to a full rebuild in a
new set of cloud accounts. Each one says what it needs, the exact commands, and what to look for.

| Way | Needs | Time | Proves |
|---|---|---|---|
| [A. Start the published image](#a-start-the-published-image) | Docker | About 10 minutes | The image runs anywhere; Airflow and the whole DAG load |
| [B. Run the tests and checks](#b-run-the-tests-and-checks) | Python tools (uv) | About 10 minutes | The code passes the same checks CI runs, with no cloud accounts |
| [C. Run the whole pipeline in new accounts](#c-run-the-whole-pipeline-in-new-accounts) | AWS, Snowflake, Google, Slack, access to the sources | About 2 hours | Everything, end to end, on a separate copy of the platform |

All commands are for Linux, macOS, or WSL2 on Windows, in a Bash terminal.

### A. Start the published image

Needs Docker (with Compose v2), Git, Bash and Python 3. About 3 GB to download the first time.

```bash
git clone https://github.com/Tbrown1998/cde_bite.git
cd cde_bite
cp .env.example .env
echo 'CDEBITE_IMAGE=tbrown98/cde_bite:latest' >> .env    # pull the published image, don't build
echo 'CDEBITE_AWS_FROM_ENV=none' >> .env                  # no cloud credentials on this machine
bash scripts/airflow-local.sh up                          # starts Postgres and Airflow, waits until healthy
bash scripts/airflow-local.sh password                    # prints the admin password
```

What to look for:

1. Open http://localhost:8080 and sign in as `admin` with the password above.
2. Open the DAG `cdebite_daily`, then the **Graph** view. Every task is there: a group per
   source, an `extract`, `new_rows` and `load` per table, `check_freshness`, a task per dbt model
   and test, `start_run` and `finish_run`.
3. `bash scripts/airflow-local.sh airflow dags list` shows the DAG with no import errors.
4. `bash scripts/airflow-local.sh down` stops it (`reset` also deletes its history).

A triggered run stops at its first task here, on purpose: the image holds no secrets, and every
task signs in to AWS and Snowflake with roles only my account trusts. To run it for real, use C.

### B. Run the tests and checks

Needs [uv](https://docs.astral.sh/uv/getting-started/installation/) (it installs the right
Python itself). These are the same checks the `quality-gates` job runs on every pull request.

```bash
git clone https://github.com/Tbrown1998/cde_bite.git
cd cde_bite
uv sync                                  # installs the pinned Python packages into .venv
uv run pytest -q                         # extract, load and orchestration tests on fakes
```

The tests use a temporary folder in place of the landing bucket, SQLite in place of Postgres,
local Parquet files in place of the bootcamp bucket, fake rows in place of the sheets and a fake
Snowflake for the loader. They prove that a second run brings only new rows, that nothing in
landing is ever deleted, and that the loader sends the right SQL.

```bash
cd dbt
uv sync
SNOWFLAKE_ACCOUNT=parse-only SNOWFLAKE_USER=parse-only uv run dbt deps
SNOWFLAKE_ACCOUNT=parse-only SNOWFLAKE_USER=parse-only uv run dbt parse --no-partial-parse
cd ..
```

`dbt parse` reads the whole dbt project (every model, test, contract and macro) without
signing in, and fails on any broken reference.

```bash
uv run pre-commit run --all-files        # every code check from the CI/CD section
```

The Terraform hooks need Terraform 1.11+ and tflint, and the Dockerfile hook needs hadolint;
skip them if those aren't installed: `SKIP=terraform_fmt,terraform_validate,terraform_tflint,hadolint uv run pre-commit run --all-files`.

The CI runs of every check on every pull request are public on the repo's
[Actions tab](https://github.com/Tbrown1998/cde_bite/actions).

### C. Run the whole pipeline in new accounts

This rebuilds the platform from this repo in a new AWS account and a new Snowflake account,
and runs the pipeline from a local machine with Docker. It doesn't need the production server or CI, which come
after it (see the end of this section).

**Needs**

- An AWS account with IAM Identity Center and an `AdministratorAccess` sign-in, the AWS CLI v2,
  Terraform 1.11+ and `jq`.
- A Snowflake account on AWS `eu-central-1`, and a user with `ACCOUNTADMIN`.
- A GitHub fork of this repo (`infra/ci` builds a sign-in for it) and the GitHub CLI.
- A Google Cloud account and the `gcloud` CLI, plus copies of the four source sheets.
- A Slack workspace (or set `CDEBITE_SLACK_ALERTS=off` in `.env` to only log alerts).
- Access to the bootcamp sources: the Supabase login and the bootcamp bucket's access key.

**Values to change.** These are my account's names and IDs; each one changes to the new account's.

| File | Value | Becomes |
|---|---|---|
| `infra/backend.hcl`, and the `state_bucket` default in `infra/ci/variables.tf`, `infra/github/variables.tf`, `infra/snowflake/variables.tf` | `cdebite-tfstate-3ff860b3` | The new state bucket (printed by `infra/bootstrap`) |
| `infra/ci/variables.tf`, `infra/github/variables.tf` | `Tbrown1998`, `cde_bite`, `tbrown98` | The fork's GitHub user and repo name, and a Docker Hub user |
| `infra/ci/terraform.tfvars` | `github_owner_id`, `repository_id` | `gh api users/<user> --jq .id`, `gh api repos/<user>/cde_bite --jq .id` |
| `infra/snowflake/terraform.tfvars`, `infra/modules/host/variables.tf`, `.github/workflows/dbt.yml`, `.env` | `ZKFALNQ` / `WD90724` / `ZKFALNQ-WD90724` | The new Snowflake organization and account name |
| `infra/aws/terraform.tfvars` | `image_tag`, `snowflake_iam_user_arn` | `""` for now (filled in below) |
| `.env` | `LANDING_BUCKET_URL`, `DBT_DEV_NAME`, `GOOGLE_SHEET_IDS` | The new landing bucket, a name for the dev schemas, the four sheet IDs |

**Build it, in this order.** Every Terraform root starts the same way:
`terraform init -backend-config=../backend.hcl`, then `terraform apply`.

1. **Sign in.** `aws sso login` (with that profile set as `AWS_PROFILE` in `.env`).
2. **State bucket.** In `infra/bootstrap/terraform.tf`, comment out the `backend "s3"` block,
   then `cd infra/bootstrap && terraform init && terraform apply`. Put the bucket name it prints
   into `infra/backend.hcl` (and the defaults listed above), un-comment the block, and run
   `terraform init -backend-config=../backend.hcl -migrate-state` so the bucket holds its own state.
3. **CI roles and boundaries.** `infra/ci`: apply. The workload boundary it creates is needed by
   the roles in the next part.
4. **Google.** `infra/google`: `gcloud auth application-default login`, apply, then share each
   of the four sheets with the `service_account_email` it prints, as Viewer. In the Google
   console, make a JSON key for that account.
5. **AWS.** `infra/aws`: apply (with `image_tag = ""` and `infra/runtime.json` off, no server or
   NAT gateway is built yet). This makes the network, the key, the buckets, ECR, the disk and the
   roles. `terraform output` shows the landing bucket.
6. **Snowflake, once by hand.** `bash infra/snowflake/bootstrap/render-bootstrap.sh` prints the
   setup SQL with the new role ARNs filled in. Paste it into a Snowsight worksheet as
   `ACCOUNTADMIN` and run all.
7. **Snowflake.** `export SNOWFLAKE_USER=LAPTOP_ADMIN`, then `infra/snowflake`: apply.
   Then `terraform output -raw storage_aws_iam_user_arn`, put it into
   `snowflake_iam_user_arn` in `infra/aws/terraform.tfvars`, and apply `infra/aws` again, so
   Snowflake's AWS user may read landing.
8. **Secrets.** Save each one in Parameter Store as a `SecureString` with
   `--key-id alias/cdebite-data` (the full command is in [infra/slack](infra/slack/README.md)):

   | Name | Value |
   |---|---|
   | `/cdebite/shared/supabase/credentials` | JSON with `host`, `database_name`, `username`, `password` |
   | `/cdebite/shared/bootcamp/aws_access_key_id` | The bootcamp access key ID |
   | `/cdebite/shared/bootcamp/aws_secret_access_key` | The bootcamp secret key |
   | `/cdebite/shared/google/sheets_sa_key` | The Google JSON key from part 4 |
   | `/cdebite/shared/slack/alerts_webhook_url` | A Slack incoming webhook (app manifest in [infra/slack](infra/slack/README.md)) |

   Then `uv run python scripts/store-sheet-ids.py` saves the sheet IDs from `.env`.
9. **Run it.** Remove the two lines added in A from `.env` (so `up` builds the image from the
   repo and uses the AWS session), then:

   ```bash
   bash scripts/airflow-local.sh up
   bash scripts/airflow-local.sh airflow dags unpause cdebite_daily
   bash scripts/airflow-local.sh airflow dags trigger cdebite_daily
   ```

   It builds into the dev schemas (`CDEBITE_DEV.DBT_<name>_*`). Watch it in the Airflow UI.

**How to tell it worked**

1. In Airflow, every task of the run is green (or pink for `nothing_new`, which is a skip).
2. Slack shows a green run summary.
3. In Snowsight:

   ```sql
   select run_id, status, failed_tasks, started_at, finished_at
   from CDEBITE_RAW.AUDIT.PIPELINE_RUNS order by started_at desc limit 5;   -- status SUCCESS

   select file_name, status, rows_loaded
   from CDEBITE_RAW.AUDIT.FILE_LOADS order by recorded_at desc limit 20;    -- every file LOADED
   ```

4. Trigger it again: the second run brings almost nothing new, and gold doesn't change.
5. Trigger it with `{"fail_extract_of": "sheets.marketing_campaigns_promos"}` as the run's
   config: that one extract fails at once, Slack gets a red alert, and the run is `FAILED` in
   `PIPELINE_RUNS`.
6. Run dbt from the same machine against the same data:

   ```bash
   cd dbt && eval "$(aws configure export-credentials --format env)"
   SNOWFLAKE_ACCOUNT=<org>-<account> SNOWFLAKE_USER=LAPTOP_ADMIN uv run dbt build
   ```

**Then production and CI.** To run it on the private server every night, as I do: fork the repo,
apply `infra/github` (it sets the repo rules and the CI secrets), add a `DOCKERHUB_TOKEN` Actions
secret, and merge a pull request. CI publishes the image; put its tag in `image_tag`, set
`runtime_enabled` to `true` in `infra/runtime.json`, and approve the apply. The server boots, and
`bash scripts/airflow-host.sh status` shows it. The full flow is in
[docs/ci-cd.md](docs/ci-cd.md) and [infra/modules/host](infra/modules/host/README.md).

---

## When something breaks

<p align="center"><img src="docs/diagrams/png/troubleshooting_map.png" alt="Troubleshooting map: from what I see to the layer to check" width="85%"></p>

Start from what I can see (a Slack message, a missing message, odd numbers), follow the arrow to
the layer, then open that layer's README at **When it breaks**. The three first questions:

1. **Did the run start?** Airflow UI (`bash scripts/airflow-host.sh tunnel`), or the latest row
   in `PIPELINE_RUNS`.
2. **Which task failed first?** The Slack alert names it; everything after it waited.
3. **Is it the data or the platform?** A failed test or freshness check is the data; a failed
   sign-in, a missing server or a timeout is the platform.

The full map, with the command that confirms each cause and the fix, is
[docs/troubleshooting.md](docs/troubleshooting.md). The recovery runbook (lost server, lost
disk, expired secret, bad release) is [docs/operations.md](docs/operations.md#recovery-runbook).

## Scaling and further reading

- [Decisions and trade-offs](docs/decisions.md): every choice I made, what I compared it with,
  and why, for example Snowflake over Postgres, dlt over Airbyte, one Spot server over
  Kubernetes or Fargate.
- [Scaling to production](docs/scaling-to-production.md): where today's design stops, and what I
  would change, in order, to run it for a whole company.
- [Architecture, layer by layer](docs/architecture.md)
- [Data model: bus matrix, star schema, every rule](docs/data-model.md)
- [Source profile: what the data looked like before I wrote any code](docs/source-profile.md)
- [Networking](docs/networking.md) · [Security](docs/security.md) · [CI/CD](docs/ci-cd.md) ·
  [Operations](docs/operations.md) · [Glossary](docs/glossary.md)
- [How to read and change my diagrams](docs/diagrams/README.md)
