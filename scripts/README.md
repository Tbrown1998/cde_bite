# scripts

**In one sentence:** The few helpers I run by hand to start Airflow on my laptop, reach the production server, and load secrets once.

Proof that each part works lives in CI (pytest, dbt builds, Terraform plans, image checks), not here.

## Before I run anything

```bash
aws sso login                      # every helper that reads AWS needs a fresh session
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN   # old exported keys break SSO
```

Run each script from anywhere inside the repo: it moves to the repo root itself.

## The helpers

| Script | What it does |
|---|---|
| `airflow-local.sh` | Runs Airflow on my laptop with Docker Compose: `up`, `password`, `airflow <command>`, `logs`, `refresh-aws`, `down`, `reset`. The image carries it too, and the production server uses it at boot |
| `airflow-host.sh` | Reaches the production server through AWS Systems Manager (no SSH, no open port): `status`, `tunnel` (Airflow UI on http://localhost:8080), `password`, `airflow <command>`, `logs`, `boot-log`, `backup`, `restore-test`, `roll` (replace the server with the newest release), `shell`, `run` |
| `encrypt-secrets-with-data-key.sh` | Re-saves my SSM secrets on my own data key instead of the AWS managed key, so each role can read only the secrets named in `infra/modules/iam` |
| `store-sheet-ids.py` | Saves my four Google Sheet IDs to SSM from my git-ignored `.env`, so they never appear in this public repo |

Scripts that belong to one tool live next to it: the CI helpers in [.github/scripts](../.github/scripts), the diagram renderer in [docs/diagrams/render](../docs/diagrams/render), the Snowflake setup SQL renderer in [infra/snowflake/bootstrap](../infra/snowflake/bootstrap).

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Every AWS call fails with `ExpiredToken` or `SSO session` | My SSO session ran out | `aws sts get-caller-identity` | `aws sso login`, then unset any exported `AWS_*` keys |
| `Permission denied` running a script | The exec bit was lost (for example after copying from Windows) | `ls -l scripts/` | `chmod +x scripts/*.sh` |
| `$'\r': command not found` | The file has Windows line endings | `file scripts/<name>.sh` | `git checkout -- scripts/` (`.gitattributes` forces LF) |
| `airflow-host.sh` says no instance | The runtime is off | `cat infra/runtime.json` | Expected when off; switch it on in a pull request first |
