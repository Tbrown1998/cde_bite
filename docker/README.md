# Docker

**In one sentence:** My whole pipeline ships as one Docker image, with Airflow, my pipeline and dbt each in its own Python environment, and Docker Compose starts it the same way on my laptop and on the production server.

<p align="center"><img src="../docs/diagrams/png/image_layout.png" alt="Inside the image and the Compose services" width="100%"></p>

<p align="center"><img src="../docs/diagrams/gif/image_release.gif" alt="From a merged change to the image in production" width="60%"></p>

How to read it:

- First picture: the purple box is the image; the grey box is what Compose starts from it. Secrets come from files next to it, never from inside it.
- Second: how a merged change becomes the image the server runs.

My pipeline ships as one image. It runs on my laptop with Docker Compose, and the same image
runs on the Airflow EC2 host.

| File | What it is |
|---|---|
| [`Dockerfile`](Dockerfile) | Airflow 3.4.1 (slim, pinned by digest) with Cosmos, plus my pipeline and dbt, each in its own virtual environment |
| [`requirements.in`](requirements.in) | The only things I add to Airflow's Python: its Postgres driver and Cosmos |
| [`requirements.txt`](requirements.txt) | The exact versions the image installs, resolved against Airflow's constraints (generated) |
| [`compose.yaml`](compose.yaml) | Postgres for Airflow's metadata, then the API server, scheduler, DAG processor and triggerer |
| [`pools.json`](pools.json) | One Airflow pool per source with one slot, imported every time Compose starts |

## Three Python environments in one image

```text
/home/airflow/.local   Airflow 3.4.1 and Cosmos only (orchestration)
/opt/pipeline-venv     dlt, snowflake-connector-python, boto3 + my extract/, load/ and
                       orchestration/ commands, exactly as uv.lock says (groups extract, load)
/opt/dbt-venv          dbt-core 1.12 and dbt-snowflake, exactly as dbt/uv.lock says
```

Airflow only orchestrates: its tasks start `/opt/pipeline-venv/bin/python -m ...` and
`/opt/dbt-venv/bin/dbt` as separate processes, so none of those libraries ever load inside
Airflow. That also keeps each side free to upgrade: dbt-core 1.12 needs `pathspec < 1.1` while
Airflow 3.4 pins `pathspec 1.1.1`, and dlt or the Snowflake connector can move without waiting for
Airflow's constraints.

Airflow's side is installed from `requirements.txt`, which
`.github/scripts/check-airflow-fit.sh --write` resolves against
[Airflow's constraints file](https://airflow.apache.org/docs/apache-airflow/stable/installation/installing-from-pypi.html),
so Cosmos can't move a version Airflow was tested with. CI fails if that file is out of date.
After changing `requirements.in`:

```bash
bash .github/scripts/check-airflow-fit.sh --write
```

The pipeline environment comes straight from `uv.lock` (`uv sync --locked`), so a change to the
`extract` or `load` groups in `pyproject.toml` only needs `uv lock`.

dbt's packages are downloaded and its manifest is built at image build time, so a running
container never reaches dbt Hub and Cosmos can draw the DAG without running dbt.

## How the image is built, in order

Docker keeps the result of each step and reuses it until something that step reads changes. So the steps that rarely change come first:

| Step | What happens | When it runs again |
|---|---|---|
| 1. Base | Starts from the official slim Airflow image, pinned by digest so it's the same bytes every time | I upgrade Airflow |
| 2. Folders | Makes the folders as root and hands them to the `airflow` user. Everything after runs as that user | Almost never |
| 3. Airflow's extras | Installs `requirements.txt`: the Postgres driver and Cosmos | I change `requirements.in` |
| 4. Pipeline environment | `uv sync --locked` into `/opt/pipeline-venv`, then imports dlt and the Snowflake connector to prove they load | `uv.lock` changes |
| 5. dbt environment | The same into `/opt/dbt-venv` | `dbt/uv.lock` changes |
| 6. dbt packages | `dbt deps` | `dbt/packages.yml` changes |
| 7. My code | `pipeline/`, `dbt/`, `airflow/dags/`, and the Compose files the server needs | Every change of mine |
| 8. dbt manifest | `dbt parse` writes `target/manifest.json`, the map Cosmos draws the DAG from | With step 7 |

A code change only redoes the last two, so a rebuild is much shorter than the first build.

`IMAGE_VERSION` is baked in as `CDEBITE_IMAGE_VERSION`. Every run saves it in `PIPELINE_RUNS`, so I can tell which release made any night's data.

## What Compose starts

| Service | What it does | Healthy when |
|---|---|---|
| `postgres` | Airflow's own database: runs, task states, results. None of the pipeline's data | `pg_isready` answers |
| `airflow-init` | Runs once and stops: updates the database's tables, creates the pools | It ends without an error |
| `airflow-apiserver` | The web page, and what running tasks report to | Its health page answers |
| `airflow-scheduler` | Decides what's due, and runs the tasks itself, up to 8 at a time | Its health page answers |
| `airflow-dag-processor` | Reads the DAG file | Its job is alive in the database |
| `airflow-triggerer` | Watches the dbt build for the model tasks, so waiting tasks don't take one of the 8 places | Same |

The order is fixed: `postgres` has to be healthy, then `airflow-init` has to finish, and only then do the other four start. All but `airflow-init` restart by themselves if they crash.

Four volumes outlive a restart:

| Volume | Holds | On the server |
|---|---|---|
| `postgres-data` | Run history | On the data disk |
| `airflow-auth` | The admin password | On the data disk |
| `airflow-logs` | Task logs | On the data disk |
| `dlt-state` | dlt's working folder | Not kept. dlt reads its bookmarks back from landing |

`compose.host.yaml` is only that last column: it points the first three at `/data`.

## The settings in `.env`

| Setting | Laptop | Server | What it changes |
|---|---|---|---|
| `CDEBITE_IMAGE` | Empty: build here | The release in ECR | Which image runs |
| `CDEBITE_AWS_FROM_ENV` | Empty: my SSO session | `instance-role` | Where AWS credentials come from. `none` starts Airflow with no cloud access |
| `CDEBITE_COMPOSE_OVERRIDE` | Empty | `docker/compose.host.yaml` | Volumes on the data disk |
| `CDEBITE_DAGS_PAUSED_AT_CREATION` | `true` | `false` | Whether the schedule starts by itself |
| `DBT_TARGET` | `dev` | `prod` | Which Snowflake database dbt builds in |
| `SNOWFLAKE_USER` | `LAPTOP_ADMIN` | `AIRFLOW_HOST` | Who signs in |
| `LANDING_BUCKET_URL`, `SNOWFLAKE_ACCOUNT` | The same on both | | Compose refuses to start without them |

On the server I don't write this file. The boot script does.

## Secrets and credentials

None are in the image. Compose reads three git-ignored files from the repo root:

- `.env`: my non-secret settings (bucket, Snowflake account and user, dbt target)
- `.env.airflow`: Airflow's Fernet key, JWT and API secrets and the Postgres password, generated
  once per machine by `scripts/airflow-local.sh`
- `.env.aws`: short-lived AWS credentials exported from my SSO session (laptop only; on the host
  the instance role takes their place)

Every task signs in to SSM, S3 and Snowflake (workload identity) with those AWS credentials.

## Published image

CD builds this image on every merge to `main` that changes it and publishes it, for
`linux/amd64` and `linux/arm64`, to ECR (`cdebite-airflow:<commit>`, private, for the Airflow
host) and Docker Hub (`tbrown98/cde_bite:<commit>` and `:latest`, public). Both registries serve
the same digest. Pull requests build it and run [`.github/scripts/check-image.sh`](../.github/scripts/check-image.sh)
on it without pushing anything (`image-build`, a required check). How to run the published
image, and how it gets there: [docs/run-the-published-image.md](../docs/run-the-published-image.md).

To run the published image here instead of building, put `CDEBITE_IMAGE=tbrown98/cde_bite:latest`
in `.env`; `airflow-local.sh up` then pulls instead of building.

## On the EC2 host

The image also carries `docker/compose.yaml`, `docker/compose.host.yaml` and
`scripts/airflow-local.sh`. My production host pulls the release image from ECR, unpacks those
three files from it and runs the same `airflow-local.sh up`, with `compose.host.yaml` on top:
Postgres, the admin password and the task logs go on the host's EBS data volume instead of
Docker volumes. Details in [infra/modules/host](../infra/modules/host/README.md).

## Commands

```bash
bash scripts/airflow-local.sh up            # build (or pull, with CDEBITE_IMAGE), start, wait until healthy
bash scripts/airflow-local.sh password      # admin password for http://localhost:8080
bash scripts/airflow-local.sh refresh-aws   # after aws sso login
bash scripts/airflow-local.sh airflow dags list
bash scripts/airflow-local.sh logs airflow-scheduler
bash scripts/airflow-local.sh down          # stop, keep run history
```

The UI listens on `127.0.0.1:8080` only.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Packs | [pipeline/](../pipeline/extract/README.md), [dbt/](../dbt/README.md), [airflow/dags](../airflow/README.md), [pipeline/sources.yml](../pipeline/sources.md) | Code and lock files |
| Built by | [.github/workflows/image.yml](../.github/workflows/README.md) | On pull requests (check only) and merges (publish) |
| Pushed to | ECR `cdebite-airflow` ([infra/modules/storage](../infra/modules/storage/README.md)), Docker Hub `tbrown98/cde_bite` | Same digest |
| Pulled by | [infra/modules/host](../infra/modules/host/README.md) | The release in `image_tag` |
| Started by | `scripts/airflow-local.sh` | Laptop and server |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Build very slow downloading packages | Docker Desktop's default network is slow to PyPI | Build log speed | The Compose build already uses `network: host`; check WSL integration is on |
| `requirements.txt is out of date` in CI | `requirements.in` changed without regenerating | CI log | `bash .github/scripts/check-airflow-fit.sh --write` |
| A container keeps restarting | Bad setting in `.env` or Postgres not ready | `bash scripts/airflow-local.sh logs <service>` | Fix `.env`, then `up` again |
| UI not reachable | It listens on `127.0.0.1:8080` only | `docker ps` shows the port | Open http://localhost:8080 on the same machine (or tunnel to the server) |
| Pulled image runs but every task fails | No AWS sign-in (expected with `CDEBITE_AWS_FROM_ENV=none`) | First task's log | See [run-the-published-image](../docs/run-the-published-image.md) |
