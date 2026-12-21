# Architecture, layer by layer

This page walks through the whole platform in the order data moves through it, one layer per
section, each with its picture. Each section ends with where to go next: the folder README for
the details, and the "When it breaks" part of that README for fixes. Words I use without
explaining are in the [glossary](glossary.md); colours and arrows are explained in the
[diagram legend](diagrams/README.md#how-to-read-my-diagrams).

<p align="center"><img src="diagrams/gif/big_picture.gif" alt="The whole platform" width="100%"></p>

| # | Layer | Lives in | One line |
|---|---|---|---|
| 1 | [Source registry](#1-source-registry) | `pipeline/sources.yml` | One list of every source table |
| 2 | [Extraction](#2-extraction) | `pipeline/extract/` | Copy what's new from each source into landing |
| 3 | [Landing](#3-landing) | S3, `infra/modules/storage` | Raw files, kept forever, never changed |
| 4 | [Bronze](#4-bronze) | `pipeline/load/`, Snowflake | Each file copied into Snowflake once |
| 5 | [Silver and gold](#5-silver-and-gold) | `dbt/` | Cleaned, joined, shaped for reporting, tested |
| 6 | [Orchestration](#6-orchestration) | `airflow/`, `pipeline/orchestration/` | Runs it all in order, retries, alerts, audit |
| 7 | [The image](#7-the-image) | `docker/` | One image holds all of it |
| 8 | [The production server](#8-the-production-server) | `infra/modules/host` | One private Spot server that replaces itself |
| 9 | [Network](#9-network) | `infra/modules/network` | Nothing gets in; everything leaves from one IP |
| 10 | [Security](#10-security) | `infra/modules/iam`, `infra/ci`, `infra/snowflake` | No stored keys; every role does one job |
| 11 | [Delivery](#11-delivery) | `.github/`, `infra/ci`, `infra/github` | Every change checked, reviewed, approved |
| 12 | [Infrastructure as code](#12-infrastructure-as-code) | `infra/` | Every cloud resource in Terraform |
| 13 | [Cost and guardrails](#13-cost-and-guardrails) | `infra/modules/account`, `infra/runtime.json` | A switch, a budget, cost tags |

## 1. Source registry

<img src="diagrams/gif/source_registry.gif" alt="sources.yml and everything that reads it" width="100%">

`pipeline/sources.yml` lists every source table once: its name, its key, and how it loads
(only new rows by a timestamp, a full copy every run, or only new files). The extract
pipelines, the bronze loader, the Airflow DAG and dbt's source list all read it, so adding a
table there adds its extract, load and Airflow tasks with no other change. A rules file checks
it on every commit, so a typo fails the pull request instead of the 02:00 run.

Next: [pipeline/sources.md](../pipeline/sources.md).

## 2. Extraction

<img src="diagrams/gif/extraction.gif" alt="How dlt reads each source" width="100%">

[dlt](https://dlthub.com/docs/intro) is a Python library that copies data from a source into
files. My three pipelines each read one source:

| Source | How it reads | What counts as new |
|---|---|---|
| Supabase Postgres (6 tables) | A Postgres connection on port 5432, through the NAT gateway | Rows whose `updated_at` (or `created_at`) moved past last run's highest value; couriers is copied whole every run |
| Bootcamp S3 bucket (2 tables) | The bootcamp's access key, through the free S3 endpoint | Files modified after last run's newest file |
| Google Sheets (4 sheets) | My read-only Google service account, through the NAT gateway | Everything, every run (sheets have no change column) |

dlt writes Parquet files and keeps its own bookmarks ("state") in the landing bucket next to
the data, so a brand-new server carries on exactly where the last one stopped. Passwords are
read from Parameter Store at run time and kept in memory only.

Next: [extract/README.md](../pipeline/extract/README.md).

## 3. Landing

<img src="diagrams/png/landing_layout.png" alt="Inside the landing bucket" width="100%">

Landing is an S3 bucket in my account that keeps exactly what each source sent, forever. The
pipeline can add files but has no permission to delete or change one, and the bucket refuses
deletes from anyone but my admin role. If anything downstream goes wrong, I can rebuild
everything from landing. Folders are the date the file arrived (UTC).

Next: [infra/modules/storage/README.md](../infra/modules/storage/README.md).

## 4. Bronze

<img src="diagrams/gif/bronze_load.gif" alt="Landing file to bronze row" width="100%">

The loader asks Snowflake to run `COPY INTO` for one table. Snowflake reads the new files
itself, through an AWS role it may assume only with my secret external ID, and appends the rows
to `CDEBITE_RAW.BRONZE.<SOURCE>__<TABLE>`, adding the file name, row number and load time to
each row. Snowflake remembers every file it loaded, so a retry never duplicates rows. A file it
can't read is skipped, recorded as `LOAD_FAILED` in `AUDIT.FILE_LOADS`, and tried again next run.

Next: [load/README.md](../pipeline/load/README.md).

## 5. Silver and gold

<img src="diagrams/gif/dbt_layers.gif" alt="Bronze to silver to gold" width="100%">

[dbt](https://docs.getdbt.com/docs/introduction) turns SQL files into tables, in dependency
order, and tests them.

- **Silver** (`CDEBITE_PROD.SILVER`, always tables): 12 staging models clean each bronze table
  (names, types, trimmed text, fixed codes, every version kept); 14 intermediate models pick the
  current version, remove repeats, keep history where it matters (restaurants and their
  contracts) and work out each courier's cost per order.
- **Gold** (`CDEBITE_PROD.GOLD`): a star schema. 7 fact tables, one per business event (order,
  order item, payment, app event, delivery, courier shift, refund), and 7 dimensions that
  describe them (date, city, user, restaurant, contract, courier, promotion). Facts only process
  what changed since the last run.

<img src="diagrams/png/gold_star_schema.png" alt="Gold star schema" width="100%">

Quality is checked on the way, and bad data stops before gold:

<img src="diagrams/gif/data_quality.gif" alt="Where bad data is caught" width="100%">

Next: [dbt/README.md](../dbt/README.md) and [data-model.md](data-model.md).

## 6. Orchestration

<img src="diagrams/gif/daily_dag.gif" alt="The daily DAG" width="100%">

[Airflow](https://airflow.apache.org/docs/apache-airflow/stable/index.html) runs the DAG
`cdebite_daily` at 02:00 Lisbon: 163 tasks, an extract, branch and load per table, a freshness
check, then a task per dbt model and test drawn by
[Cosmos](https://astronomer.github.io/astronomer-cosmos/). Airflow only orchestrates: every
task starts a command in its own Python environment and keeps its one-line JSON result.

<img src="diagrams/gif/task_runner.gif" alt="How a task runs a command" width="100%">

When a task fails it retries; when the retries run out Slack hears about it, and the run's
summary always goes out:

<img src="diagrams/gif/retries_and_alerts.gif" alt="Retries and alerts" width="100%">

Next: [airflow/README.md](../airflow/README.md), [orchestration/README.md](../pipeline/orchestration/README.md),
[operations.md](operations.md).

## 7. The image

<img src="diagrams/png/image_layout.png" alt="Inside the image" width="100%">

One Docker image carries Airflow, my pipeline and dbt, each in its own Python environment so
their libraries never clash. Docker Compose starts Postgres (Airflow's own database) and four
Airflow services from it. No secret is ever inside the image.

Next: [docker/README.md](../docker/README.md), [run-the-published-image.md](run-the-published-image.md).

## 8. The production server

<img src="diagrams/gif/host_lifecycle.gif" alt="Host lifecycle" width="100%">

Production is one EC2 server in an Auto Scaling group of one, on Spot (spare capacity at a
discount that AWS can take back with two minutes' notice). If the server disappears, the group
starts a new one, which re-attaches the same data disk, so Airflow's history survives. On every
stop it backs Airflow's database up to S3. It exists only while `infra/runtime.json` is on.

Next: [infra/modules/host/README.md](../infra/modules/host/README.md).

## 9. Network

<img src="diagrams/gif/private_network.gif" alt="The private network" width="100%">

The server lives in a private subnet: no public IP, no inbound rule, nothing on the internet
can open a connection to it. It reaches the internet only through the NAT gateway, from one
fixed IP, on ports 443 and 5432 only. S3 traffic goes through a free gateway endpoint and never
leaves AWS. I reach the server through AWS Systems Manager, with no open port.

Next: [networking.md](networking.md), [infra/modules/network/README.md](../infra/modules/network/README.md).

## 10. Security

<img src="diagrams/gif/sign_in_map.gif" alt="Every sign-in" width="100%">

No password or key for my own systems exists anywhere. I sign in with AWS Identity Center,
GitHub Actions with short-lived OIDC tokens, the server with its instance role, and Snowflake
trusts all three through workload identity (an AWS-signed request instead of a password). Only
the outside services' secrets (Supabase, the bootcamp key, Google, Slack) sit in Parameter
Store, encrypted with my own key. Every role can do its one job and nothing else.

Next: [security.md](security.md).

## 11. Delivery

<img src="diagrams/gif/commit_to_production.gif" alt="From commit to production" width="100%">

Nothing reaches `main` except a squash-merged pull request whose five required checks are
green, and nothing reaches AWS until I approve the Terraform apply. Merges that change the
image publish it to ECR and Docker Hub.

Next: [ci-cd.md](ci-cd.md), [.github/workflows/README.md](../.github/workflows/README.md).

## 12. Infrastructure as code

<img src="diagrams/png/terraform_stacks.png" alt="Terraform stacks" width="100%">

Every root folder under `infra/` has its own state file in one encrypted S3 bucket. `infra/aws`
builds everything I run in AWS from five modules, and `infra/snowflake` reads its outputs, so CI
applies aws, then snowflake. Four roots (bootstrap, ci, github, google) only ever run from my
laptop, because they hold the state store, CI's own permissions, or credentials CI must never
have.

Next: [infra/README.md](../infra/README.md).

## 13. Cost and guardrails

<img src="diagrams/png/cost_guardrails.png" alt="Cost and guardrails" width="100%">

Next: [infra/modules/account/README.md](../infra/modules/account/README.md).
