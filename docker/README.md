# Docker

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
`scripts/ci/check-airflow-fit.sh --write` resolves against
[Airflow's constraints file](https://airflow.apache.org/docs/apache-airflow/stable/installation/installing-from-pypi.html),
so Cosmos can't move a version Airflow was tested with. CI fails if that file is out of date.
After changing `requirements.in`:

```bash
bash scripts/ci/check-airflow-fit.sh --write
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
the same digest. Pull requests build it and run [`scripts/ci/check-image.sh`](../scripts/ci/check-image.sh)
on it without pushing anything (`image-build`, a required check). How to run the published
image, and how it gets there: [docs/run-the-published-image.md](../docs/run-the-published-image.md).

To run the published image here instead of building, put `CDEBITE_IMAGE=tbrown98/cde_bite:latest`
in `.env`; `airflow-local.sh up` then pulls instead of building.

## On the EC2 host

The image also carries `docker/compose.yaml`, `docker/compose.host.yaml` and
`scripts/airflow-local.sh`. My production host pulls the release image from ECR, unpacks those
three files from it and runs the same `airflow-local.sh up`, with `compose.host.yaml` on top:
Postgres, the admin password and the task logs go on the host's EBS data volume instead of
Docker volumes. Details in [infra/host](../infra/host/README.md).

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
