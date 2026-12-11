#!/usr/bin/env bash
# My dlt pipelines run inside Airflow's own Python, so their libraries must install
# next to Airflow without moving any of Airflow's pinned versions. Airflow publishes a
# constraints file per release with the exact version of every library it was tested
# with. This resolves Airflow plus my "extract" dependency group against that file
# (a dry run, nothing is installed) and fails if the two can't live together.
#
#   bash scripts/ci/check-airflow-fit.sh            # Airflow version from AIRFLOW_VERSION or 3.4.0
set -euo pipefail

AIRFLOW_VERSION="${AIRFLOW_VERSION:-3.4.0}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
URL="https://raw.githubusercontent.com/apache/airflow/constraints-${AIRFLOW_VERSION}/constraints-${PYTHON_VERSION}.txt"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

curl -fsSL -o "$work/constraints.txt" "$URL"

{
  echo "apache-airflow==${AIRFLOW_VERSION}"
  python3 -c '
import tomllib
with open("pyproject.toml", "rb") as f:
    print("\n".join(tomllib.load(f)["dependency-groups"]["extract"]))
'
} > "$work/requirements.txt"

if ! uv pip compile --quiet --python-version "$PYTHON_VERSION" \
  --constraint "$work/constraints.txt" "$work/requirements.txt" -o "$work/resolved.txt"; then
  echo "FAIL  my extract dependencies don't fit Airflow ${AIRFLOW_VERSION}'s constraints"
  exit 1
fi

echo "OK    extract dependencies fit Airflow ${AIRFLOW_VERSION} (Python ${PYTHON_VERSION}):"
grep -iE '^(dlt|sqlalchemy|pyarrow|s3fs|boto3|pydantic|gspread|psycopg2-binary)==' "$work/resolved.txt" \
  | sed 's/^/      /'
