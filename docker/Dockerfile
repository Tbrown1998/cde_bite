# My pipeline image: Airflow 3 to orchestrate, plus the two environments that do the work.
#
#   docker compose -f docker/compose.yaml build        (scripts/airflow-local.sh does this)
#
# Three Python environments, on purpose. Airflow only orchestrates: it starts the other two
# as separate processes and never imports their libraries.
#   /home/airflow/.local   Airflow and Cosmos only. Installed from docker/requirements.txt,
#                          resolved against Airflow's constraints file.
#   /opt/pipeline-venv     dlt, the Snowflake connector and my extract/, load/ and
#                          orchestration/ commands, exactly as uv.lock says (groups extract
#                          and load). Upgrading dlt never has to wait for Airflow, and the
#                          reverse.
#   /opt/dbt-venv          dbt-core and dbt-snowflake from dbt/uv.lock. dbt-core 1.12 needs an
#                          older pathspec than Airflow 3.4 pins, so they can't share one.

# The slim image has Airflow and nothing else: I add only the libraries I use.
# Tag for people, digest so the base can't change under the same tag.
FROM apache/airflow:slim-3.4.1-python3.12@sha256:905da62be50f8121ff4ee61efd567bf196ac575dd86f5fce487fdb53ef06f4f8

ARG IMAGE_VERSION=local
ENV CDEBITE_HOME=/opt/cde_bite \
    DBT_VENV=/opt/dbt-venv \
    PIPELINE_VENV=/opt/pipeline-venv \
    CDEBITE_IMAGE_VERSION=${IMAGE_VERSION}
# The DAG imports orchestration.runner from my code; the DAG itself lives in the image.
ENV PYTHONPATH=${CDEBITE_HOME} \
    AIRFLOW__CORE__DAGS_FOLDER=${CDEBITE_HOME}/airflow/dags \
    AIRFLOW__CORE__LOAD_EXAMPLES=false \
    DBT_PROJECT_DIR=${CDEBITE_HOME}/dbt \
    DBT_PROFILES_DIR=${CDEBITE_HOME}/dbt \
    DBT_SEND_ANONYMOUS_USAGE_STATS=false \
    UV_PYTHON_DOWNLOADS=never \
    UV_NO_CACHE=1

USER root
# /opt/airflow/auth and /opt/airflow/dlt become volumes in docker/compose.yaml; creating
# them here gives the new volumes the airflow user as owner.
RUN mkdir -p ${CDEBITE_HOME} ${DBT_VENV} ${PIPELINE_VENV} /opt/airflow/auth /opt/airflow/dlt \
    && chown airflow:0 ${CDEBITE_HOME} ${DBT_VENV} ${PIPELINE_VENV} /opt/airflow/auth /opt/airflow/dlt \
    && chmod g+rwx ${CDEBITE_HOME} ${DBT_VENV} ${PIPELINE_VENV} /opt/airflow/auth /opt/airflow/dlt
USER airflow

# ---- Airflow's Python: Airflow's Postgres driver and Cosmos (pinned, constraint-checked) ----
COPY --chown=airflow:0 docker/requirements.txt /tmp/requirements.txt
RUN uv pip install --requirement /tmp/requirements.txt \
    && rm /tmp/requirements.txt

# ---- The pipeline's own environment, exactly as uv.lock says (extract and load groups) ----
WORKDIR ${CDEBITE_HOME}
COPY --chown=airflow:0 pyproject.toml uv.lock ./
RUN UV_PROJECT_ENVIRONMENT=${PIPELINE_VENV} uv sync --locked --no-install-project \
        --no-default-groups --group extract --group load \
        --python /usr/python/bin/python3 \
    && ${PIPELINE_VENV}/bin/python -c "import dlt, snowflake.connector; print('dlt', dlt.__version__)"

# ---- dbt's own environment, exactly as dbt/uv.lock says (default groups, no edr) ----
WORKDIR ${CDEBITE_HOME}/dbt
COPY --chown=airflow:0 dbt/pyproject.toml dbt/uv.lock ./
RUN UV_PROJECT_ENVIRONMENT=${DBT_VENV} uv sync --locked --no-install-project \
        --python /usr/python/bin/python3 \
    && ${DBT_VENV}/bin/dbt --version

# ---- dbt packages, downloaded once at build time (the runtime never reaches dbt Hub) ----
COPY --chown=airflow:0 dbt/packages.yml dbt/package-lock.yml dbt/dbt_project.yml ./
RUN SNOWFLAKE_ACCOUNT=build SNOWFLAKE_USER=build ${DBT_VENV}/bin/dbt deps

# ---- My code. Changes most often, so it comes last and rebuilds fast ----
WORKDIR ${CDEBITE_HOME}
COPY --chown=airflow:0 config/ config/
COPY --chown=airflow:0 extract/ extract/
COPY --chown=airflow:0 load/ load/
COPY --chown=airflow:0 orchestration/ orchestration/
COPY --chown=airflow:0 dbt/ dbt/
COPY --chown=airflow:0 airflow/dags/ airflow/dags/
COPY --chown=airflow:0 docker/pools.json docker/pools.json
# The Compose files and their helper travel with the image, so my EC2 host runs exactly
# the Compose setup this image was built and checked with (it unpacks them at boot).
COPY --chown=airflow:0 docker/compose.yaml docker/compose.host.yaml docker/
COPY --chown=airflow:0 scripts/airflow-local.sh scripts/airflow-local.sh

# dbt's manifest, made at build time: Cosmos reads it to draw one Airflow task per model
# without running dbt every time the scheduler parses the DAG. Parsing needs no sign-in.
WORKDIR ${CDEBITE_HOME}/dbt
RUN SNOWFLAKE_ACCOUNT=build SNOWFLAKE_USER=build ${DBT_VENV}/bin/dbt parse --no-partial-parse --quiet \
    && test -s target/manifest.json \
    && rm -rf logs \
    && chmod -R g+rwX ${CDEBITE_HOME}

WORKDIR /opt/airflow

# The containers that need a health check (API server, scheduler, dag processor,
# triggerer) each get their own in docker/compose.yaml: one image, different jobs.
HEALTHCHECK NONE
