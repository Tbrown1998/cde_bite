# cde_bite

I'm building the data platform for **CDEBite**, a food delivery company, as my Core Data Engineers capstone (Cohort 3).

Airflow runs the whole daily pipeline from one Docker image: dlt extracts the sources (Supabase Postgres, S3 Parquet events, Google Sheets) as Parquet with load metadata into an S3 landing bucket, Snowflake loads them, and dbt models them (bronze, silver, gold). All infrastructure is Terraform, in a private AWS network in Frankfurt (eu-central-1).

> Work in progress. I add architecture, setup and run instructions as each part lands.

## Repository layout

| Folder | What lives there | Status |
|---|---|---|
| `infra/` | Terraform: state backend, GitHub settings, CI roles, account guardrails, Google, AWS network and storage, Snowflake | State backend, GitHub, CI, account, Google, network, storage, workload roles and Snowflake done |
| `analysis/` | Source profiling notebooks (DuckDB) and the row count snapshot | Profiling done |
| `config/` | `sources.yml`, the single list of every source table | Done |
| `extract/` | dlt pipelines: Supabase, the bootcamp S3 bucket and Google Sheets into landing | Done |
| `load/` | Bronze loader: COPY INTO from landing into `CDEBITE_RAW.BRONZE`, with a file-level audit and quarantine | Done |
| `tests/` | pytest for the extract pipelines and the bronze loader, on fake sources | Done |
| `dbt/` | dbt project (its own uv environment): bronze sources, silver staging and intermediate, gold star schema | Done |
| `airflow/` | DAGs and Airflow settings | Planned |
| `docker/` | Dockerfile and Compose files for the published image | Planned |
| `.github/` | Pull request template, CI/CD workflows | Quality gates and Terraform plan/apply done; image build planned |
| `scripts/` | Checks I run to prove each part works | Ongoing |
| `docs/` | Source profile, data model, then architecture, decisions and runbooks | Source profile and data model done |

## Developer setup

Needs WSL2 Ubuntu (or Linux), [uv](https://docs.astral.sh/uv/), Terraform 1.11+, tflint, hadolint, jq, the AWS CLI and the GitHub CLI.

```bash
uv sync                        # creates .venv with the pinned Python packages
uv sync --project dbt          # creates dbt/.venv (dbt can't share Airflow's Python)
uv run pre-commit install      # runs the quality gates on every commit
uv run pre-commit run --all-files
```

How I run the Terraform folders is in [infra/README.md](infra/README.md).

## Quality gates

Every commit runs file hygiene checks, gitleaks (secrets), ruff (Python), the source registry rules, sqlfluff (SQL), shellcheck, terraform fmt/validate, tflint, actionlint (workflows), Checkov and hadolint. Direct commits and pushes to `main` are blocked; every change goes through a squash-merged pull request.

On every pull request GitHub Actions runs the same hooks, the extract and loader tests, a check that my extract and loader libraries fit Airflow's constraints, a parse of the whole dbt project, scans the whole Git history with gitleaks, and posts a `terraform plan` for each AWS folder as a PR comment. Three checks must pass before a PR can merge: `quality-gates`, `secret-scan` and `terraform-plan`. After the merge, Terraform changes wait for my approval in the `production` environment before they are applied. CI signs in to AWS with short-lived OIDC tokens, so no AWS keys are stored in GitHub. Details in [infra/README.md](infra/README.md#how-changes-reach-aws).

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
| `scripts/check-dbt-models.sh` | dbt builds silver and gold with every test passing, gold row counts match the sources, no personal data in gold, an incremental rerun merges 0 rows, a full refresh gives identical facts; with `--prod`, REPORTER reads gold and is refused silver |
