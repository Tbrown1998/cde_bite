# cde_bite

Data platform for **CDEBite**, a food delivery company. Built for the Core Data Engineers capstone (Cohort 3).

Sources (Supabase Postgres, S3 Parquet events, Google Sheets) are extracted by Airbyte into an S3 landing bucket, loaded into Snowflake, modelled with dbt (bronze, silver, gold) and orchestrated by Airflow. All infrastructure is Terraform in a private AWS network in Frankfurt (eu-central-1).

> Work in progress. Architecture, setup and run instructions arrive as each build step lands.

## Repository layout

| Folder | What lives there | Arrives in |
|---|---|---|
| `infra/` | Terraform: AWS, Snowflake, Google, GitHub settings | Steps 2, 4 to 8, 10 |
| `config/` | `sources.yml`, the single list of every source table | Step 10 |
| `dbt/` | dbt project: bronze sources, silver, gold | Steps 12 to 13 |
| `airflow/` | DAGs and Airflow settings | Step 14 |
| `docker/` | Dockerfile and Compose files for the image graders run | Step 15 |
| `.github/` | CI/CD workflows | Step 5 |
| `scripts/` | Check scripts for each build step | Every step |
| `docs/` | Architecture, decisions, runbooks | Step 19 |

## Developer setup

Needs WSL2 Ubuntu (or Linux), [uv](https://docs.astral.sh/uv/), Terraform 1.11+, tflint and hadolint.

```bash
uv sync                        # creates .venv with the pinned Python packages
uv run pre-commit install      # runs the quality gates on every commit
uv run pre-commit run --all-files
```

## Quality gates

Every commit runs: file hygiene checks, gitleaks (secrets), ruff (Python), sqlfluff (SQL), shellcheck, terraform fmt/validate, tflint, Checkov and hadolint. Direct commits to `main` are blocked; all changes go through a pull request.
