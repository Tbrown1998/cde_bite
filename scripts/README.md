# scripts

**In one sentence:** The scripts I run from my laptop to prove each part of the project works, plus the helpers I use to run, reach and look after it.

<p align="center"><img src="../docs/diagrams/png/checks_map.png" alt="Which check script proves which layer" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/checks_map.png) · Source: [checks_map.mmd](../docs/diagrams/src/checks_map.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Left to right is the order things depend on each other: tools and accounts first, then AWS, then the data path, then running it, then the reviews.
- When something is wrong, find the layer in the picture and run the check in that box. Each check names the first thing that fails.

Every check prints one line per thing it tests (`OK`, `FAIL` or `WARN`) and ends with `ALL OK` or a count of failures. None of them changes production, except where the table says so (for example, a throwaway test instance that the script deletes again).

## Before I run anything

```bash
aws sso login                      # every check that reads AWS or Snowflake needs a fresh session
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN   # old exported keys break SSO
bash scripts/check-tools.sh        # every tool installed and signed in
```

Run every script from anywhere inside the repo: each one moves to the repo root itself.

## The checks

| Script | What it proves | About how long |
|---|---|---|
| `check-tools.sh` | Every tool is installed and signed in | Seconds |
| `check-accounts.sh` | AWS, GitHub, Docker Hub, SSM secrets, Google Sheets and Slack access all work | Under a minute |
| `check-quality-gates.sh` | Repo layout, uv lock, pre-commit hooks, and gitleaks blocking a fake token | A few minutes |
| `check-state-and-github.sh` | State bucket settings, encrypted state files, no Terraform drift, GitHub ruleset, a direct push to `main` refused | A few minutes |
| `check-ci-oidc.sh` | OIDC provider, exact role trust, each CI role allowed and refused the right actions (IAM policy simulator), production approval gate, required checks, account guardrails applied by CI | A few minutes |
| `check-network.sh` | No public subnets, no inbound path, egress only through the NAT gateway's Elastic IP, S3 through the gateway endpoint, flow logs in S3, the runtime switch matches the repo | A few minutes |
| `probe-network.sh` | With real traffic from a throwaway `t4g.nano` (deleted at the end): no public IP, egress from my Elastic IP, S3 reachable, nothing outside AWS reachable when the runtime is off | About 5 minutes |
| `check-storage-and-roles.sh` | Data key, buckets, ECR and data volume match their design; each workload role allowed its job and refused the rest | A few minutes |
| `check-snowflake.sh` | Snowflake matches `infra/snowflake`, the landing trust works, my laptop signs in with my AWS session, the Airflow user is locked to my Elastic IP | A few minutes |
| `check-source-profile.sh` | Profiling files and findings complete, notebooks stored without outputs, no emails or phone numbers committed, live source row counts compared with the snapshot | A few minutes |
| `check-extract-pipelines.sh` | Registry valid, tests pass, libraries fit Airflow, every pipeline lands Parquet with load columns, a second run only brings new rows, nothing in landing deleted or overwritten, a fresh dlt folder carries on | 10 to 15 minutes |
| `check-bronze-load.sh` | Every landing file is in bronze with the same row count, a second load adds 0 files, a corrupt file is skipped and recorded in `AUDIT.FILE_LOADS`, a new source column appears with no code change | 5 to 10 minutes |
| `check-dbt-models.sh` | dbt builds silver and gold with every test passing, gold row counts match the sources, no personal data in gold, an incremental rerun merges 0 rows, a full refresh gives identical facts; with `--prod`, REPORTER reads gold and is refused silver | 10 to 15 minutes |
| `check-dbt-pr-builds.sh` | `CI_DBT` signs in only through its AWS role, `CI_TRANSFORMER` is refused every write outside `CDEBITE_CI`, a throwaway PR builds just its changed model, then its schemas are dropped when it closes | About 10 minutes |
| `check-airflow-dag.sh` | Quick (default): the image keeps dlt, the connector and dbt out of Airflow's Python, every container is healthy, the DAG has its tasks. `--smoke`: one table extracted and loaded. `--full`: a full run is green and audited, a second run leaves gold unchanged, a forced failure alerts Slack | Quick: 5 minutes. `--full`: 45 minutes or more |
| `check-image-publishing.sh` | The newest image on `main` is in ECR and on Docker Hub with the same digest, for amd64 and arm64, with provenance and an SBOM, no critical scan findings; a fresh clone pulls it anonymously and starts Airflow | About 10 minutes |
| `check-production-host.sh` | One private Spot instance on the newest AMI, IMDSv2, no public IP, no inbound rule, no key pair, holding the data volume, all five services healthy on the release image. `--run`: a production run is green, posts to Slack and is audited | A few minutes; `--run` about 10 |
| `run-failure-drills.sh` | Production fails the way I designed it to and recovers: stale sources, a broken credential, a failing dbt test, a backfill, a terminated host, a backup restore. Pass one drill name at a time. Details in [docs/operations.md](../docs/operations.md) | 5 to 15 minutes per drill |
| `review-security.sh` | Root MFA, leftover IAM users and keys, every role policy through IAM Access Analyzer, no unexpected external access, every Checkov skip with its reason, the budget and this month's cost | A few minutes |
| `review_flow_logs.py` | From the NAT gateway's flow logs: which internet hosts and ports my network reached, and what knocked on my Elastic IP | Under a minute |
| `check_diagrams.py` | Every diagram picture matches its source in `docs/diagrams/src` (pre-commit runs it) | Seconds |

The Python files named `check_*.py` (`check_airflow.py`, `check_bronze.py`, `check_dbt.py`, `check_dbt_pr_builds.py`, `check_landing.py`, `check_snowflake.py`) are the parts of the checks above that talk to Snowflake, S3 or Airflow. The shell scripts call them; I don't run them on their own.

## The helpers

| Script | What it does |
|---|---|
| `airflow-local.sh` | Runs Airflow on my laptop with Docker Compose: `up`, `password`, `airflow <command>`, `logs`, `refresh-aws`, `down`, `reset` |
| `airflow-host.sh` | Reaches the production server through AWS Systems Manager (no SSH, no open port): `status`, `tunnel` (Airflow UI on http://localhost:8080), `password`, `airflow <command>`, `logs`, `boot-log`, `backup`, `restore-test`, `roll` (replace the server with the newest release), `shell`, `run` |
| `render-diagrams.sh` | Redraws every diagram in `docs/diagrams` from its source, in Docker (see [docs/diagrams/README.md](../docs/diagrams/README.md)) |
| `encrypt-secrets-with-data-key.sh` | Re-saves my SSM secrets on my own data key instead of the AWS managed key, so each role can read only the secrets named in `infra/iam` |
| `render-snowflake-bootstrap.sh` | Prints the one-time Snowflake setup SQL with my role ARNs and credit quota filled in, ready to paste into Snowsight |
| `store-sheet-ids.py` | Saves my four Google Sheet IDs to SSM from my git-ignored `.env`, so they never appear in this public repo |

## ci/

Small scripts that only GitHub Actions runs, kept here so I can read and test them like any other script.

| Script | What it does |
|---|---|
| `ci/check-image.sh` | Checks one built image: Airflow version, non-root user, dbt and dlt kept out of Airflow's Python, the DAG parses with a task per table and per dbt node |
| `ci/check-airflow-fit.sh` | Proves Cosmos fits Airflow's published constraints and that `docker/requirements.txt` is up to date (`--write` rewrites it) |
| `ci/plan-fingerprint.sh` | A SHA-256 of the changes in a saved Terraform plan, so the apply job can prove it applies exactly what I approved |
| `ci/post-plan.sh` | Posts a Terraform plan on the pull request, with my AWS account ID masked |

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | Every folder | Each check reads the code it proves, for example `infra/network` for `check-network.sh` |
| Signs in to | AWS (SSO), Snowflake (my AWS session, no password), GitHub (`gh`), Slack | Read-only calls, plus the throwaway resources named above |
| Called by | [.github/workflows](../.github/README.md) | The `ci/` scripts |
| Called by | [docs/operations.md](../docs/operations.md), [docs/troubleshooting.md](../docs/troubleshooting.md) | Which check to run for which symptom |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Every AWS line fails with `ExpiredToken` or `SSO session` | My SSO session ran out | `aws sts get-caller-identity` | `aws sso login`, then unset any exported `AWS_*` keys |
| `Permission denied` running a script | The exec bit was lost (for example after copying from Windows) | `ls -l scripts/` | `chmod +x scripts/*.sh scripts/ci/*.sh` |
| `$'\r': command not found` | The file has Windows line endings | `file scripts/<name>.sh` | `git checkout -- scripts/` (`.gitattributes` forces LF) |
| A Snowflake check fails at sign-in | AWS session expired, or my laptop role isn't the one Snowflake trusts | `bash scripts/check-snowflake.sh` | `aws sso login`; see [infra/snowflake](../infra/snowflake/README.md#when-it-breaks) |
| `check-production-host.sh` says no instance | The runtime is off | `cat infra/runtime.json` | Expected when off; switch it on in a pull request first |
| A check says `FAIL` on one line only | That one thing drifted | Read the line: it names the resource | Fix that layer, then re-run only this check |
