# Docker

**In one sentence:** My whole pipeline ships as one Docker image, with Airflow, my pipeline and dbt each in its own Python environment, and Docker Compose starts it the same way on my laptop and on the production server.

<p align="center"><img src="../docs/diagrams/png/image_layout.png" alt="Inside the image and the Compose services" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/image_layout.png) · Source: [image_layout.mmd](../docs/diagrams/src/image_layout.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

<p align="center"><img src="../docs/diagrams/gif/image_release.gif" alt="From a merged change to the image in production" width="100%"></p>

<sub>Still picture: [PNG](../docs/diagrams/png/image_release.png) · Source: [image_release.mmd](../docs/diagrams/src/image_release.mmd) · [How to read my diagrams](../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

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
| Packs | [pipeline/](../pipeline/extract/README.md), [dbt/](../dbt/README.md), [airflow/dags](../airflow/README.md), [config/](../pipeline/sources.md) | Code and lock files |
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
