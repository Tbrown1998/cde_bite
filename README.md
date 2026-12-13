# cde_bite

I'm building the data platform for **CDEBite**, a food delivery company, as my Core Data Engineers capstone (Cohort 3).

Airflow runs the whole daily pipeline from one Docker image: dlt extracts the sources (Supabase Postgres, S3 Parquet events, Google Sheets) as Parquet with load metadata into an S3 landing bucket, Snowflake loads them, and dbt models them (bronze, silver, gold). All infrastructure is Terraform, in a private AWS network in Frankfurt (eu-central-1).

> Work in progress. I add architecture, setup and run instructions as each part lands.

## Repository layout

| Folder | What lives there | Status |
|---|---|---|
| `infra/` | Terraform: state backend, GitHub settings, CI roles, account guardrails, Google, AWS network and storage, Snowflake, the production Airflow host | State backend, GitHub, CI, account, Google, network, storage, workload roles, Snowflake and the host done |
| `analysis/` | Source profiling notebooks (DuckDB) and the row count snapshot | Profiling done |
| `config/` | `sources.yml`, the single list of every source table | Done |
| `extract/` | dlt pipelines: Supabase, the bootcamp S3 bucket and Google Sheets into landing | Done |
| `load/` | Bronze loader: COPY INTO from landing into `CDEBITE_RAW.BRONZE`, with a file-level audit and quarantine | Done |
| `orchestration/` | How Airflow starts each command (`runner.py`), plus the run audit (`AUDIT.PIPELINE_RUNS`) and Slack alerts | Done |
| `tests/` | pytest for the extract pipelines, the bronze loader and the run audit and alerts, on fakes | Done |
| `dbt/` | dbt project (its own uv environment): bronze sources, silver staging and intermediate, gold star schema | Done |
| `airflow/` | The daily DAG: extract and load per table, freshness, dbt through Cosmos, alerts and run audit | Done |
| `docker/` | The pipeline image (Airflow 3 to orchestrate, my pipeline and dbt each in its own environment) and Docker Compose | Image, Compose and publishing done |
| `.github/` | Pull request template, CI/CD workflows | Quality gates, Terraform plan/apply and image build/publish done |
| `scripts/` | Checks I run to prove each part works | Ongoing |
| `docs/` | Source profile, data model, operations (alerts, failure drills, recovery runbook), then architecture and decisions | Source profile, data model and operations done |

## Developer setup

Needs WSL2 Ubuntu (or Linux), [uv](https://docs.astral.sh/uv/), Terraform 1.11+, tflint, hadolint, jq, the AWS CLI and the GitHub CLI.

```bash
uv sync                        # creates .venv with the pinned Python packages
uv sync --project dbt          # creates dbt/.venv (dbt can't share Airflow's Python)
uv run pre-commit install      # runs the quality gates on every commit
uv run pre-commit run --all-files
```

How I run the Terraform folders is in [infra/README.md](infra/README.md).

## Running the pipeline

```bash
aws sso login
bash scripts/airflow-local.sh up          # builds my image and starts Airflow in Docker Compose
```

Airflow is then at http://localhost:8080 (user `admin`, password from
`bash scripts/airflow-local.sh password`). The DAG and its choices are in
[airflow/README.md](airflow/README.md), the image in [docker/README.md](docker/README.md).

The same image is published to Docker Hub on every merge, so it runs on any machine with
Docker and nothing built: [docs/run-the-published-image.md](docs/run-the-published-image.md).

In production the same image runs on a private EC2 instance in Frankfurt: an Auto Scaling group
of one on Spot, no public IP, reached only through AWS Systems Manager, with Airflow's database
on its own EBS volume. It builds `prod` daily at 02:00 Lisbon while the runtime switch
(`infra/runtime.json`) is on: [infra/host/README.md](infra/host/README.md).

```bash
bash scripts/airflow-host.sh status       # the production host and its services
bash scripts/airflow-host.sh tunnel       # its Airflow UI on http://localhost:8080
```

How it alerts me, the failure drills I run against it and what I do when something breaks:
[docs/operations.md](docs/operations.md).

## Quality gates

Every commit runs file hygiene checks, gitleaks (secrets), ruff (Python), the source registry rules, sqlfluff (SQL), shellcheck, terraform fmt/validate, tflint, actionlint (workflows), Checkov and hadolint. Direct commits and pushes to `main` are blocked; every change goes through a squash-merged pull request.

On every pull request GitHub Actions runs the same hooks, the extract, loader and run audit tests, a check that Cosmos fits Airflow's constraints (and that `docker/requirements.txt` matches), a parse of the whole dbt project, scans the whole Git history with gitleaks, and posts a `terraform plan` for each AWS folder as a PR comment. Five checks must pass before a PR can merge: `quality-gates`, `secret-scan`, `terraform-plan`, `image-build` (the image builds and passes its checks) and `dbt-pr-build` (changed dbt models and everything downstream build and pass their tests on real data in `CDEBITE_CI`, with the schemas dropped when the PR closes). After a merge that changes the image, CD builds it for amd64 and arm64 and publishes it to ECR and Docker Hub with the same digest. After the merge, Terraform changes wait for my approval in the `production` environment before they are applied. CI signs in to AWS with short-lived OIDC tokens, so no AWS keys are stored in GitHub. Details in [infra/README.md](infra/README.md#how-changes-reach-aws).

## Checks

| Script | What it proves |
|---|---|
| `scripts/check-tools.sh` | Every tool is installed and signed in |
| `scripts/check-accounts.sh` | AWS, GitHub, Docker Hub, SSM secrets, Google Sheets and Slack access all work |
| `scripts/check-quality-gates.sh` | Repo layout, uv lock, pre-commit hooks, and gitleaks blocking a fake token |
| `scripts/check-state-and-github.sh` | State bucket settings, encrypted state files, no Terraform drift, GitHub ruleset, a direct push to `main` refused |
| `scripts/check-ci-oidc.sh` | OIDC provider, exact role trust, each CI role allowed and refused the right actions (IAM policy simulator), production approval gate, required checks, account guardrails applied by CI |
| `scripts/check-source-profile.sh` | Profiling files and findings complete, notebooks stored without outputs, no emails or phone numbers committed, live source row counts compared with the snapshot |
| `scripts/check-extract-pipelines.sh` | Registry valid, tests pass, libraries fit Airflow, every pipeline lands Parquet with load columns, a second run only brings new rows, nothing in landing deleted or overwritten, a fresh dlt folder carries on |
| `scripts/check-bronze-load.sh` | Every landing file is in bronze with the same row count, a second load adds 0 files, a corrupt file is skipped and recorded in `AUDIT.FILE_LOADS`, a new source column appears with no code change, no Terraform drift |
| `scripts/check-airflow-dag.sh` | Quick (default): the image keeps dlt, the connector and dbt out of Airflow's Python, every container is healthy, the DAG has extract, branch and load tasks per table. `--smoke`: one table extracted and loaded from the container. `--full`: a full DAG run is green and audited, a second run leaves gold unchanged, a forced failure alerts Slack and is recorded |
| `scripts/check-image-publishing.sh` | The newest image on `main` is in ECR and on Docker Hub with the same digest, for amd64 and arm64, with its commit baked in, a provenance attestation and an SBOM, no critical ECR scan findings, `image-build` required; then a fresh clone pulls it anonymously and starts Airflow with no build and no credentials |
| `scripts/check-dbt-pr-builds.sh` | `CI_DBT` signs in only through its AWS role, `CI_TRANSFORMER` is refused every write outside `CDEBITE_CI`, and a throwaway PR builds just its changed model into `PR_<number>_GOLD` (production untouched), then drops every `PR_<number>*` schema when it closes |
| `scripts/check-dbt-models.sh` | dbt builds silver and gold with every test passing, gold row counts match the sources, no personal data in gold, an incremental rerun merges 0 rows, a full refresh gives identical facts; with `--prod`, REPORTER reads gold and is refused silver |
| `scripts/run-failure-drills.sh` | Production fails the way I designed it to and recovers: stale sources, a broken credential and a failing dbt test each stop the right tasks and alert Slack; a backfill of a past day leaves gold identical; a terminated host is replaced with its data and history intact; the newest backup restores. Details in [docs/operations.md](docs/operations.md) |
| `scripts/review-security.sh` | Root MFA, leftover IAM users and keys, every role policy through IAM Access Analyzer validation, no external access, every Checkov skip with its reason, the budget and this month's cost |
| `scripts/review_flow_logs.py` | From the NAT gateway's flow logs: which internet hosts and ports my network reached, and what knocked on my Elastic IP |
| `scripts/check-production-host.sh` | The host is one private Spot instance in my subnet on the newest patched AMI, with IMDSv2, no public IP, no inbound rule and no key pair; it holds the data volume, its traffic leaves through my Elastic IP, all five services are healthy on the release image, building prod as `AIRFLOW_HOST` with the instance role. `--run`: a production run is green, posts to Slack and is audited with the release image |
