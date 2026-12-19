# cde_bite

I built the data platform for **CDEBite**, a food delivery company, as my Core Data Engineers
capstone (Cohort 3). Every night it copies CDEBite's data out of three places, checks it,
cleans it, and turns it into tables that a Power BI report reads. It runs on its own, tells me
in Slack when anything goes wrong, and costs about 6 USD a month while it's switched off.

This page tells the whole story from the top. Each folder has its own README that goes one
level deeper, and [docs/](docs/README.md) covers the parts that span several folders. Every
technical word is explained in the [glossary](docs/glossary.md).

**Contents:** [What it does](#what-it-does-in-plain-words) ·
[The big picture](#the-big-picture) · [A day in the life](#a-day-in-the-life-of-the-data) ·
[Where it runs](#where-it-runs) · [The layers](#the-layers-one-by-one) ·
[Map of the repo](#map-of-the-repo) · [When something breaks](#when-something-breaks) ·
[Run it](#run-it-yourself) · [Quality gates](#quality-gates) · [Checks](#checks) ·
[Cost](#cost) · [Reporting](#reporting) · [Further reading](#further-reading)

## What it does, in plain words

CDEBite's data lives in three places I don't own:

| Source | What it holds | How much |
|---|---|---|
| Supabase (a Postgres database) | The app's tables: users, restaurants, orders, order items, payments, couriers | About 74,000 rows |
| An S3 bucket the bootcamp owns | App events (what people tap in the app) and courier GPS pings, as Parquet files | About 157,000 rows in 62 files |
| Four Google Sheets | Marketing promos, restaurant commission contracts, courier shifts, refunds and disputes | About 4,400 rows |

Every night at 02:00 Lisbon time my platform:

1. **Copies** anything new from all three into my own storage, untouched (the *landing* bucket).
2. **Loads** those files into Snowflake, exactly as they arrived (*bronze*).
3. **Cleans** them: fixes formats, removes repeats, joins the sources together (*silver*).
4. **Shapes** them into tables built for reporting: one table per business event, like orders
   or deliveries, surrounded by tables that describe them, like restaurants or dates (*gold*).
5. **Tests** the data at every step, and stops before bad data reaches gold.
6. **Reports** the result to Slack, green or red, and keeps a record of every run.

Power BI reads gold. Nobody runs anything by hand.

## The big picture

<p align="center"><img src="docs/diagrams/gif/big_picture.gif" alt="The whole platform: sources on the left, my private AWS network in the middle, Snowflake and Power BI on the right" width="100%"></p>

<sub>Still picture: [PNG](docs/diagrams/png/big_picture.png) · Source: [big_picture.mmd](docs/diagrams/src/big_picture.mmd) · How to read every diagram: [legend](docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it (the numbers on the arrows follow the order of a run):

- **Blue moving arrows carry data.** Grey arrows are commands and releases. Green is an alert.
- **1, extract.** dlt, a Python tool running on my Airflow server, reads each source and only
  takes what is new since the last run.
- **2, write.** It writes what it read as Parquet files into my landing bucket in S3. Nothing in
  landing is ever changed or deleted, so I can always go back to exactly what a source sent.
- **3, load.** Snowflake copies each new file into a bronze table. Each file loads once, ever.
- **4, transform.** dbt builds silver and gold inside Snowflake, testing as it goes.
- **5, report.** Power BI reads gold.
- **6, alert.** Every failure, and the summary of every run, goes to Slack.
- **The orange box is my AWS account in Frankfurt.** The dashed box inside it is my private
  network: nothing on the internet can open a connection into it. Everything going out leaves
  through the NAT gateway from one fixed public IP address, which is the only address Snowflake
  accepts for my pipeline's login.
- **Parameter Store** holds the passwords for the sources, encrypted. The server reads them
  at run time and never writes them to disk.
- **GitHub** holds the code. Every change is checked there, and GitHub builds the Docker image
  the server runs.

Everything lives in Frankfurt (AWS `eu-central-1`), next to the source bucket, and everything
outside the code (network, storage, permissions, Snowflake, the server) is written as Terraform.

## A day in the life of the data

<p align="center"><img src="docs/diagrams/gif/daily_run.gif" alt="One daily run: start, extract and load per table, freshness check, dbt, finish and Slack" width="100%"></p>

<sub>Still picture: [PNG](docs/diagrams/png/daily_run.png) · Source: [daily_run.mmd](docs/diagrams/src/daily_run.mmd)</sub>

1. **02:00 Lisbon.** Airflow, the scheduler, starts the `cdebite_daily` run.
2. **`start_run`** writes a row in `CDEBITE_RAW.AUDIT.PIPELINE_RUNS` saying the run started.
3. **For each of the 12 source tables:** `extract` copies new rows into landing; `new_rows` looks
   at what landed; if there is something (or the table is a full copy every day) `load` copies
   it into bronze, otherwise `nothing_new` records that there was nothing to do. The three
   sources run side by side; the tables of one source run one after another.
4. **`check_freshness`** makes sure the daily sources really are from today. If one is stale,
   the run stops here, so gold is never rebuilt on old data.
5. **dbt** builds silver, then gold, as one task per model and per test, so a failure points at
   exactly one table.
6. **`finish_run`** writes the result to the audit row (status, rows, files, failed tasks) and
   posts the summary to Slack. It runs even when something earlier failed.

A full run on the production server takes about 3 minutes. A second run on the same day
changes nothing in gold: every step is safe to repeat.

## Where it runs

<p align="center"><img src="docs/diagrams/png/where_it_runs.png" alt="The same image runs on my laptop, on the production host, and on a grader's machine" width="85%"></p>

<sub>Source: [where_it_runs.mmd](docs/diagrams/src/where_it_runs.mmd)</sub>

The whole pipeline is one Docker image. The same image runs in three places; only where the
AWS credentials come from changes.

| Where | How it starts | What it builds | AWS credentials |
|---|---|---|---|
| My laptop | `bash scripts/airflow-local.sh up` | My own dev schemas in Snowflake | My SSO session |
| Production: one private EC2 server in Frankfurt | Automatically when it boots | `prod`, daily at 02:00 Lisbon | The server's instance role |
| Anyone's machine | `docker pull tbrown98/cde_bite` | Airflow and the DAG start; runs need my AWS account | None (nothing secret is in the image) |

The production server only exists while I switch the runtime on (`infra/runtime.json`), so it
costs nothing between demos. Its Airflow history lives on its own disk that outlives it.

## The layers, one by one

Each layer has a picture and a page. Start with the one that matches the problem.

| Layer | What it does | Picture | Read more |
|---|---|---|---|
| Source registry | One list of every source table that every other part reads | [source_registry](docs/diagrams/gif/source_registry.gif) | [pipeline/sources.yml](pipeline/sources.md) |
| Extraction | dlt copies new rows from each source into landing | [extraction](docs/diagrams/gif/extraction.gif), [landing layout](docs/diagrams/png/landing_layout.png) | [pipeline/extract/](pipeline/extract/README.md) |
| Bronze load | Snowflake copies each landing file into bronze, once | [bronze_load](docs/diagrams/gif/bronze_load.gif) | [pipeline/load/](pipeline/load/README.md) |
| Silver and gold | dbt cleans, joins, and builds the star schema, testing every step | [dbt_layers](docs/diagrams/gif/dbt_layers.gif), [star schema](docs/diagrams/png/gold_star_schema.png), [data quality](docs/diagrams/gif/data_quality.gif) | [dbt/](dbt/README.md), [data model](docs/data-model.md) |
| Orchestration | Airflow runs every step in order, with retries and alerts | [daily_dag](docs/diagrams/gif/daily_dag.gif), [retries and alerts](docs/diagrams/gif/retries_and_alerts.gif), [task runner](docs/diagrams/gif/task_runner.gif) | [airflow/](airflow/README.md), [pipeline/orchestration/](pipeline/orchestration/README.md) |
| The image | One Docker image holds Airflow, my pipeline and dbt | [image_layout](docs/diagrams/png/image_layout.png) | [docker/](docker/README.md) |
| Network | Private network, one fixed IP out, nothing in | [private_network](docs/diagrams/gif/private_network.gif), [allowlists](docs/diagrams/gif/allowlists.gif) | [networking](docs/networking.md), [infra/modules/network](infra/modules/network/README.md) |
| Security | Who can sign in to what, with no stored keys | [sign_in_map](docs/diagrams/gif/sign_in_map.gif), [aws_roles](docs/diagrams/png/aws_roles.png) | [security](docs/security.md), [infra/modules/iam](infra/modules/iam/README.md) |
| Storage | Buckets, the encryption key, the image registry, the server's disk | [storage_and_keys](docs/diagrams/png/storage_and_keys.png) | [infra/modules/storage](infra/modules/storage/README.md) |
| Snowflake | Databases, roles, users and the warehouse | [snowflake_layout](docs/diagrams/png/snowflake_layout.png) | [infra/snowflake](infra/snowflake/README.md) |
| Production server | One private Spot server that replaces itself and keeps its data | [host_lifecycle](docs/diagrams/gif/host_lifecycle.gif), [reaching the host](docs/diagrams/gif/reaching_the_host.gif) | [infra/modules/host](infra/modules/host/README.md) |
| Delivery | Every change is checked, reviewed and approved before it reaches AWS | [commit_to_production](docs/diagrams/gif/commit_to_production.gif), [image_release](docs/diagrams/gif/image_release.gif) | [ci-cd](docs/ci-cd.md), [.github/](.github/README.md) |
| Infrastructure as code | Every cloud resource is Terraform, in stacks applied in order | [terraform_stacks](docs/diagrams/png/terraform_stacks.png) | [infra/](infra/README.md) |
| Cost | What costs money and what stops it running away | [cost_guardrails](docs/diagrams/png/cost_guardrails.png) | [infra/modules/account](infra/modules/account/README.md) |

[docs/architecture.md](docs/architecture.md) walks through all of them in order, with every
picture inline.

## Map of the repo

| Folder | What lives there |
|---|---|
| [`pipeline/sources.yml`](pipeline/sources.md) | `sources.yml`, the single list of every source table |
| [`pipeline/extract/`](pipeline/extract/README.md) | dlt pipelines: Supabase, the bootcamp S3 bucket and Google Sheets into landing |
| [`pipeline/load/`](pipeline/load/README.md) | The bronze loader: COPY INTO from landing, with a record of every file |
| [`dbt/`](dbt/README.md) | The dbt project: silver cleaning and the gold star schema, with its tests |
| [`airflow/`](airflow/README.md) | The daily DAG |
| [`pipeline/orchestration/`](pipeline/orchestration/README.md) | How Airflow starts each step, the run audit and Slack alerts |
| [`docker/`](docker/README.md) | The pipeline image and Docker Compose |
| [`infra/`](infra/README.md) | Terraform for AWS, Snowflake, GitHub and Google: one root per state, plus the modules `infra/aws` uses |
| [`.github/`](.github/README.md) | CI/CD workflows and the pull request template |
| [`scripts/`](scripts/README.md) | Helpers to run Airflow on my laptop, reach the production server and load secrets |
| [`tests/`](tests/README.md) | Unit tests for extract, load and orchestration, on fakes |
| [`docs/`](docs/README.md) | Architecture, networking, security, CI/CD, operations, troubleshooting, data model, decisions, glossary, diagrams |

## When something breaks

<p align="center"><img src="docs/diagrams/png/troubleshooting_map.png" alt="Troubleshooting map: from what I see to the layer to check" width="85%"></p>

<sub>Source: [troubleshooting_map.mmd](docs/diagrams/src/troubleshooting_map.mmd)</sub>

Start from what I can see (a Slack message, a missing message, odd numbers), follow the arrow
to the layer, then open that layer's README at **When it breaks**. The full map, with the
command that confirms each cause and the fix, is
[docs/troubleshooting.md](docs/troubleshooting.md). The recovery runbook (lost server, lost
disk, expired secret) is [docs/operations.md](docs/operations.md).

## Run it yourself

The published image runs on any machine with Docker, nothing built:
[docs/run-the-published-image.md](docs/run-the-published-image.md).

```bash
git clone https://github.com/Tbrown1998/cde_bite.git && cd cde_bite
cp .env.example .env
echo 'CDEBITE_IMAGE=tbrown98/cde_bite:latest' >> .env
echo 'CDEBITE_AWS_FROM_ENV=none' >> .env
bash scripts/airflow-local.sh up          # Airflow on http://localhost:8080
bash scripts/airflow-local.sh password    # the admin password
```

### Developer setup

Needs WSL2 Ubuntu (or Linux), [uv](https://docs.astral.sh/uv/), Terraform 1.11+, tflint,
hadolint, jq, Docker, the AWS CLI and the GitHub CLI.

```bash
uv sync                        # creates .venv with the pinned Python packages
uv sync --project dbt          # creates dbt/.venv (dbt can't share Airflow's Python)
uv run pre-commit install      # runs the quality gates on every commit
uv run pre-commit run --all-files
```

How I run the Terraform folders is in [infra/README.md](infra/README.md).

### Running the pipeline on my laptop

```bash
aws sso login
bash scripts/airflow-local.sh up          # builds my image and starts Airflow in Docker Compose
```

The DAG and its choices are in [airflow/README.md](airflow/README.md), the image in
[docker/README.md](docker/README.md).

### Production

```bash
bash scripts/airflow-host.sh status       # the production host and its services
bash scripts/airflow-host.sh tunnel       # its Airflow UI on http://localhost:8080
```

How it alerts me, the failure tests I ran against it and what I do when something breaks:
[docs/operations.md](docs/operations.md).

## Quality gates

Every commit runs file hygiene checks, gitleaks (secrets), ruff (Python), the source registry
rules, sqlfluff (SQL), shellcheck, terraform fmt/validate, tflint, actionlint (workflows),
Checkov, hadolint and a check that every diagram matches its source. Direct commits and pushes
to `main` are blocked; every change goes through a squash-merged pull request.

Five checks must pass before a pull request can merge: `quality-gates`, `secret-scan`,
`terraform-plan`, `image-build` and `dbt-pr-build`. After a merge, Terraform changes wait for
my approval before they are applied, and image changes are built for amd64 and arm64 and
published to ECR and Docker Hub with the same digest. CI signs in to AWS with short-lived OIDC
tokens, so no AWS keys are stored in GitHub. The whole path is in [docs/ci-cd.md](docs/ci-cd.md).

## Checks

CI is the proof: unit tests, the image check, dbt builds on Snowflake for every pull request,
and Terraform plans for every root on every pull request and every Monday. In production, every
daily run writes an audit row and posts its summary to Slack.

## Cost

| What | Cost |
|---|---|
| Always on: Elastic IP, KMS key, the server's data disk, S3 and ECR storage | about 5.75 USD a month |
| Only while the runtime is on: NAT gateway, the Spot server and its root disk | about 0.10 USD an hour |
| Snowflake | per second while the warehouse runs; a resource monitor stops it at 30 credits a month |

A 15 USD monthly budget emails me at 50 % and 80 % spent, and as soon as the month's forecast goes
over. Details: [infra/modules/account](infra/modules/account/README.md).

## Reporting

<!-- reporting:start -->
The Power BI report reads gold through its own read-only Snowflake user. This section gets
its diagram and page list once the report lands in `reporting/`.
<!-- reporting:end -->

## Further reading

- [Architecture, layer by layer](docs/architecture.md)
- [Data model: bus matrix, star schema, every rule](docs/data-model.md)
- [Source profile: what the data looked like before I wrote any code](docs/source-profile.md)
- [Operations: alerts, failure tests, recovery](docs/operations.md)
- [Decisions and trade-offs](docs/decisions.md)
- [Scaling to production](docs/scaling-to-production.md)
- [Glossary](docs/glossary.md)
