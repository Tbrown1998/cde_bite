# Three Python environments: Airflow only orchestrates and starts the other two as processes.
#   /home/airflow/.local   Airflow + Cosmos (Airflow's constraints)
#   /opt/pipeline-venv     dlt, Snowflake connector, pipeline/ (uv.lock)
#   /opt/dbt-venv          dbt (dbt/uv.lock). dbt 1.12 needs an older pathspec than Airflow 3.4.

FROM apache/airflow:slim-3.4.1-python3.12@sha256:905da62be50f8121ff4ee61efd567bf196ac575dd86f5fce487fdb53ef06f4f8

ENV CDEBITE_HOME=/opt/cde_bite \
    DBT_VENV=/opt/dbt-venv \
    PIPELINE_VENV=/opt/pipeline-venv
ENV PYTHONPATH=${CDEBITE_HOME} \
    AIRFLOW__CORE__DAGS_FOLDER=${CDEBITE_HOME}/airflow/dags \
    AIRFLOW__CORE__LOAD_EXAMPLES=false \
    DBT_PROJECT_DIR=${CDEBITE_HOME}/dbt \
    DBT_PROFILES_DIR=${CDEBITE_HOME}/dbt \
    DBT_SEND_ANONYMOUS_USAGE_STATS=false \
    UV_PYTHON_DOWNLOADS=never \
    UV_NO_CACHE=1

USER root
# Created here so the Compose volumes get airflow as owner.
RUN mkdir -p ${CDEBITE_HOME} ${DBT_VENV} ${PIPELINE_VENV} /opt/airflow/auth /opt/airflow/dlt \
    && chown airflow:0 ${CDEBITE_HOME} ${DBT_VENV} ${PIPELINE_VENV} /opt/airflow/auth /opt/airflow/dlt \
    && chmod g+rwx ${CDEBITE_HOME} ${DBT_VENV} ${PIPELINE_VENV} /opt/airflow/auth /opt/airflow/dlt
USER airflow

# Airflow's constraints file keeps every version to one Airflow was tested with.
RUN uv pip install "apache-airflow[postgres]==3.4.1" "astronomer-cosmos==1.16.0" \
        --constraint https://raw.githubusercontent.com/apache/airflow/constraints-3.4.1/constraints-3.12.txt

WORKDIR ${CDEBITE_HOME}
COPY --chown=airflow:0 pyproject.toml uv.lock ./
RUN UV_PROJECT_ENVIRONMENT=${PIPELINE_VENV} uv sync --locked --no-install-project \
        --no-default-groups --group extract --group load \
        --python /usr/python/bin/python3 \
    && ${PIPELINE_VENV}/bin/python -c "import dlt, snowflake.connector; print('dlt', dlt.__version__)"

WORKDIR ${CDEBITE_HOME}/dbt
COPY --chown=airflow:0 dbt/pyproject.toml dbt/uv.lock ./
RUN UV_PROJECT_ENVIRONMENT=${DBT_VENV} uv sync --locked --no-install-project \
        --python /usr/python/bin/python3 \
    && ${DBT_VENV}/bin/dbt --version

# dbt packages at build time; the runtime never reaches dbt Hub.
COPY --chown=airflow:0 dbt/packages.yml dbt/package-lock.yml dbt/dbt_project.yml ./
RUN SNOWFLAKE_ACCOUNT=build SNOWFLAKE_USER=build ${DBT_VENV}/bin/dbt deps

# My code last, it changes most.
WORKDIR ${CDEBITE_HOME}
COPY --chown=airflow:0 pipeline/ pipeline/
COPY --chown=airflow:0 dbt/ dbt/
COPY --chown=airflow:0 airflow/dags/ airflow/dags/
COPY --chown=airflow:0 docker/pools.json docker/pools.json
# The EC2 host unpacks these at boot so it runs the Compose setup built with this image.
COPY --chown=airflow:0 docker/compose.yaml docker/compose.host.yaml docker/
COPY --chown=airflow:0 scripts/airflow-local.sh scripts/airflow-local.sh

# Cosmos reads the manifest instead of running dbt on every DAG parse.
WORKDIR ${CDEBITE_HOME}/dbt
RUN SNOWFLAKE_ACCOUNT=build SNOWFLAKE_USER=build ${DBT_VENV}/bin/dbt parse --no-partial-parse --quiet \
    && test -s target/manifest.json \
    && rm -rf logs \
    && chmod -R g+rwX ${CDEBITE_HOME}

WORKDIR /opt/airflow

# Down here because it changes with every commit, and would undo the build cache above it.
ARG IMAGE_VERSION=local
ENV CDEBITE_IMAGE_VERSION=${IMAGE_VERSION}

# Health checks are per service in docker/compose.yaml.
HEALTHCHECK NONE
