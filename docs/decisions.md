# Decisions and trade-offs

Every choice that shaped the platform, what I picked, what I turned down, and why. Each one
was made for this project's size: one daily batch, about 30 MB, one person, a tight budget.

## Platform

| Decision | I picked | I turned down | Why |
|---|---|---|---|
| Where everything runs | AWS Frankfurt (`eu-central-1`) | Other regions | The source bucket is in Frankfurt: no cross-region transfer, data stays in the EU |
| Warehouse | Snowflake on AWS Frankfurt, X-Small | Redshift, Databricks | Per-second billing that sleeps when idle; workload identity so no passwords |
| Production compute | Same image on one private EC2 server, Auto Scaling group of one on Spot | ECS Fargate, EKS, MWAA | Cheapest way to run one nightly batch; same Compose setup as my laptop; replaces itself |
| Airflow's database | Postgres in a container on its own encrypted EBS volume, daily dumps to S3 | RDS | RDS costs about 15 USD a month more; the volume plus dumps cover recovery |
| Runtime switch | `infra/runtime.json` creates or destroys the NAT gateway and the server | Leaving them on | The NAT gateway alone costs about 38 USD a month if left on |

## Data

| Decision | I picked | I turned down | Why |
|---|---|---|---|
| Extraction | dlt, inside my image | Airbyte (self-hosted or Cloud), custom scripts | One Python library instead of a second platform to host; anyone can run it; data stays in my network |
| Raw storage | An append-only landing bucket in S3, Parquet | Loading straight into Snowflake | I can always rebuild from exactly what the sources sent |
| Loading | `COPY INTO` through a storage integration | Snowpipe, a dbt macro | Runs once a night in the DAG; Snowflake tracks every loaded file; no extra service |
| Bad files | The table's load fails and Slack tells me | Skipping the file and keeping my own record of it | A red task is harder to miss than a row in a table, and it takes no extra code |
| Processing engine | SQL in Snowflake | Spark | 30 MB fits in memory a thousand times over; Spark would add a cluster for nothing |
| Layers | Landing, bronze, silver, gold | Fewer layers | Each layer has one job, and a failure shows which one |
| Silver | Always tables | Views | Cleaning happens once; gold and anyone reading silver see the same rows |
| Gold | Star schema with enforced contracts | Wide flat tables | Reporting tools and analysts work best with stars; contracts stop a column changing silently |
| History | SCD2 for restaurants and contracts, built from bronze in dbt | dbt snapshots | Bronze keeps every version already, so history can be rebuilt any time |
| Building facts | Rebuild them every run | Incremental merge | A few minutes at 30 MB; a merge needs code in every model to work out what changed |
| Metadata | One list of sources (`sources.yml`), Airflow's run history, two load columns in bronze, dbt docs | A governance database | Enough for 12 tables; nothing extra to run |

## Orchestration

| Decision | I picked | I turned down | Why |
|---|---|---|---|
| Orchestrator | Airflow 3 | Dagster, cron | Required by the brief, and the standard |
| How tasks run | Each task starts a command in its own Python environment | Running dlt and dbt inside Airflow's Python, DockerOperator | Their libraries don't fit Airflow's pinned versions; no Docker socket in the container |
| dbt in Airflow | Cosmos, watcher mode | One BashOperator for all of dbt | A task per model and test, but dbt starts once |
| Task granularity | A task per table, a pool per source | A task per source | A failure names one table and the rest carry on |
| Schedule | 02:00 Lisbon, one run at a time, no catchup | Catchup | The next run picks up everything since the last; no races on dlt state |
| Alerts | Slack webhook from SSM: red per failed task, green per finished run | Email | Where I already look |

## Security and network

| Decision | I picked | I turned down | Why |
|---|---|---|---|
| Network | Private subnets only, regional NAT with a fixed IP | Public subnets, a NAT instance | Nothing can connect in; one IP for allowlists |
| Reaching the server | SSM Session Manager port forwarding | SSH, a bastion | No open port, no key, every session logged |
| Secrets | SSM Parameter Store, encrypted | Secrets Manager | Free, and enough for six values that rotate by hand |
| Snowflake sign-in | Workload identity federation | Key pairs, passwords | Nothing to leak or rotate |
| CI sign-in to AWS | GitHub OIDC, a role per job | Stored access keys | Nothing to leak |
| Snowflake CI users | Not IP locked | A self-hosted runner in my network | GitHub's runner IPs change; OIDC already limits who can sign in |
| Encryption | AWS's own keys for data, one key of mine for Terraform's state | One key of my own for data | Free, with nothing to manage. Each role's permissions already limit it to its own files and secrets, so a second key check adds work and no protection I need |

## Delivery

| Decision | I picked | I turned down | Why |
|---|---|---|---|
| Terraform CI/CD | GitHub Actions: plan on PRs, apply after my approval | Atlantis, Terraform Cloud | No server to run; approval gate built into GitHub |
| State | One S3 bucket, a key per stack, S3 native locking | DynamoDB locks | Fewer resources; supported since Terraform 1.11 |
| Image registries | ECR (private, for the server) and Docker Hub (public, for anyone), same digest | One registry | The server pulls privately inside AWS; anyone can pull it without an account |
| Python tooling | uv, ruff, sqlfluff, pre-commit, gitleaks, tflint, Checkov, hadolint | Separate linters per person | One command runs every gate, the same locally and in CI |
| dbt version | dbt Core 1.12 | dbt v2 | v2 can't sign in to Snowflake with workload identity yet |
| Diagrams | Mermaid text, plus two hand-placed SVG overviews, rendered to PNG, SVG and GIF by a script | Drawing tools | Diagrams change with the code, in the same pull request |
