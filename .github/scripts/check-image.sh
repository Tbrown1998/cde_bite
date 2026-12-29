#!/usr/bin/env bash
# Starts a built image without any credentials and checks the parts a run needs.
#
#   bash .github/scripts/check-image.sh <image>
set -euo pipefail

docker run --rm --interactive --entrypoint bash "${1:?which image?}" -euo pipefail <<'IN_THE_IMAGE'
cd "$CDEBITE_HOME"
echo "Release $CDEBITE_IMAGE_VERSION, user $(id -u)"
test "$(id -u)" != 0

echo "The pipeline and dbt start in their own Python"
"$PIPELINE_VENV/bin/python" -c "import pipeline.extract.__main__, pipeline.load, pipeline.slack"
"$DBT_VENV/bin/dbt" --version
test -d dbt/dbt_packages/dbt_utils

echo "The files the server unpacks are there"
ls docker/compose.yaml docker/compose.host.yaml scripts/airflow-local.sh

echo "The DAG loads, with every source table and dbt model in it"
python - <<'PYTHON'
import yaml
from airflow.dag_processing.dagbag import DagBag

bag = DagBag("airflow/dags")
assert not bag.import_errors, bag.import_errors
tasks = bag.dags["cdebite_daily"].task_ids
tables = [t for s in yaml.safe_load(open("pipeline/sources.yml"))["sources"] for t in s["tables"]]
assert sum(t.endswith(".extract") for t in tasks) == len(tables)
assert any(t.startswith("dbt.") and "fct_orders" in t for t in tasks)
print(len(tasks), "tasks")
PYTHON
IN_THE_IMAGE

echo "IMAGE OK: $1"
