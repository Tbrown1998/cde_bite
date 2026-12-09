# cde_bite

I'm building the data platform for **CDEBite**, a food delivery company, as my Core Data Engineers capstone (Cohort 3).

Airbyte extracts the sources (Supabase Postgres, S3 Parquet events, Google Sheets) into an S3 landing bucket. Snowflake loads them, dbt models them (bronze, silver, gold) and Airflow orchestrates the daily run. All infrastructure is Terraform, in a private AWS network in Frankfurt (eu-central-1).

> Work in progress. I add architecture, setup and run instructions as each part lands.

## Repository layout

| Folder | What lives there | Status |
|---|---|---|
| `infra/` | Terraform: state backend, GitHub settings, Google, AWS network and storage, Snowflake | State backend, GitHub and Google done |
| `config/` | `sources.yml`, the single list of every source table | Planned |
| `dbt/` | dbt project: bronze sources, silver, gold | Planned |
| `airflow/` | DAGs and Airflow settings | Planned |
| `docker/` | Dockerfile and Compose files for the published image | Planned |
| `.github/` | Pull request template, CI/CD workflows | Template done, workflows planned |
| `scripts/` | Checks I run to prove each part works | Ongoing |
| `docs/` | Architecture, decisions, runbooks | Planned |

## Developer setup

Needs WSL2 Ubuntu (or Linux), [uv](https://docs.astral.sh/uv/), Terraform 1.11+, tflint, hadolint, the AWS CLI and the GitHub CLI.

```bash
uv sync                        # creates .venv with the pinned Python packages
uv run pre-commit install      # runs the quality gates on every commit
uv run pre-commit run --all-files
```

How I run the Terraform folders is in [infra/README.md](infra/README.md).

## Quality gates

Every commit runs file hygiene checks, gitleaks (secrets), ruff (Python), sqlfluff (SQL), shellcheck, terraform fmt/validate, tflint, Checkov and hadolint. Direct commits and pushes to `main` are blocked; every change goes through a squash-merged pull request.

## Checks

| Script | What it proves |
|---|---|
| `scripts/check-tools.sh` | Every tool is installed and signed in |
| `scripts/check-accounts.sh` | AWS, GitHub, Docker Hub, SSM secrets, Google Sheets and Slack access all work |
| `scripts/check-quality-gates.sh` | Repo layout, uv lock, pre-commit hooks, and gitleaks blocking a fake token |
| `scripts/check-state-and-github.sh` | State bucket settings, encrypted state files, no Terraform drift, GitHub ruleset, a direct push to `main` refused |
