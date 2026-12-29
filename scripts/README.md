# scripts

**In one sentence:** The few helpers I run by hand to start Airflow on my laptop and reach the production server.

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

Scripts that belong to one tool live next to it: the CI helpers in [.github/scripts](../.github/scripts), the diagram renderer in [docs/diagrams/render](../docs/diagrams/render), the Snowflake setup SQL renderer in [infra/snowflake/bootstrap](../infra/snowflake/bootstrap).

## `airflow-local.sh`, in detail

`up` does this, on my laptop and on the server:

1. Reads `.env` and stops if there isn't one.
2. Makes `.env.airflow` the first time: random keys for Airflow and a database password. It never replaces it, because Airflow couldn't read its own saved secrets with a new key.
3. Exports my SSO session into `.env.aws`. On the server it skips this, since the instance role signs.
4. Builds the image, or pulls it if `CDEBITE_IMAGE` is set.
5. Starts Compose and waits until every service says it's healthy.

| Command | What it does | What I lose |
|---|---|---|
| `refresh-aws` | Exports a new AWS session and restarts what needs it | Nothing |
| `down` | Stops the containers | Nothing. Run history stays |
| `reset` | Stops them and deletes the volumes. Asks first | Run history, logs, the admin password |
| `compose <anything>` | Any Compose command with the right files and settings | Depends on the command |

## `airflow-host.sh`, in detail

The server has no public address and no open port, so nothing here connects to it directly. AWS passes the message:

1. The script asks the Auto Scaling group which instance is running. If there's none, it says so and stops.
2. It sends the command to AWS Systems Manager, using my SSO session.
3. An agent on the server is already connected to AWS from the inside. It picks the command up and runs it as root.
4. The script asks for the result every 2 seconds, prints it, and passes on whether it worked.

`tunnel` and `shell` keep that connection open. `tunnel` ties port 8080 on my laptop to port 8080 on the server, which is how I see the Airflow page.

`roll` replaces the server with one on the newest launch template. The old one stops first and saves its database, because only one server can hold the disk. Airflow is away for about 5 to 10 minutes, and history comes back with the disk.

A normal check on a running server:

```bash
bash scripts/airflow-host.sh status
bash scripts/airflow-host.sh airflow dags list-runs cdebite_daily
bash scripts/airflow-host.sh tunnel          # then http://localhost:8080
```

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Every AWS call fails with `ExpiredToken` or `SSO session` | My SSO session ran out | `aws sts get-caller-identity` | `aws sso login`, then unset any exported `AWS_*` keys |
| `Permission denied` running a script | The exec bit was lost (for example after copying from Windows) | `ls -l scripts/` | `chmod +x scripts/*.sh` |
| `$'\r': command not found` | The file has Windows line endings | `file scripts/<name>.sh` | `git checkout -- scripts/` (`.gitattributes` forces LF) |
| `airflow-host.sh` says no instance | The runtime is off | `cat infra/runtime.json` | Expected when off; switch it on in a pull request first |
