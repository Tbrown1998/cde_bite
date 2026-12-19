#!/usr/bin/env bash
# Airflow's own Python in my image holds only Airflow, its Postgres driver and Cosmos
# (docker/requirements.in). My extract and load code has its own environment, so it
# isn't part of this. Airflow publishes a constraints file per release with the exact
# version of every library it was tested with. This resolves docker/requirements.in
# against that file and fails if Cosmos can't live next to Airflow.
#
# The result is docker/requirements.txt, the exact list my image installs into Airflow's
# Python. The check also fails when that file is out of date.
#
#   bash .github/scripts/check-airflow-fit.sh            # check (CI runs this)
#   bash .github/scripts/check-airflow-fit.sh --write    # rewrite docker/requirements.txt
#
# Airflow version from AIRFLOW_VERSION, or the one in docker/Dockerfile.
set -euo pipefail

cd "$(dirname "$0")/../.."
DOCKERFILE_VERSION=$(sed -nE 's#^FROM apache/airflow:slim-([0-9.]+)-python.*#\1#p' docker/Dockerfile)
AIRFLOW_VERSION="${AIRFLOW_VERSION:-$DOCKERFILE_VERSION}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
URL="https://raw.githubusercontent.com/apache/airflow/constraints-${AIRFLOW_VERSION}/constraints-${PYTHON_VERSION}.txt"
LOCKED=docker/requirements.txt

if [[ "$AIRFLOW_VERSION" != "$DOCKERFILE_VERSION" ]]; then
  echo "FAIL  AIRFLOW_VERSION ${AIRFLOW_VERSION} differs from the image's base (${DOCKERFILE_VERSION} in docker/Dockerfile)"
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

curl -fsSL -o "$work/constraints.txt" "$URL"

{
  echo "apache-airflow==${AIRFLOW_VERSION}"
  grep -vE '^\s*(#|$)' docker/requirements.in
} > "$work/requirements.in"

# uv keeps the versions already in the output file when they still fit, so a run with no
# change to my inputs gives the same file instead of picking up new patch releases.
[[ -f "$LOCKED" ]] && cp "$LOCKED" "$work/resolved.txt"
if ! uv pip compile --quiet --python-version "$PYTHON_VERSION" --no-annotate --no-header \
  --constraint "$work/constraints.txt" "$work/requirements.in" -o "$work/resolved.txt"; then
  echo "FAIL  Cosmos doesn't fit Airflow ${AIRFLOW_VERSION}'s constraints"
  exit 1
fi

{
  echo "# Exact versions my image installs into Airflow's own Python. Don't edit by hand:"
  echo "#   bash .github/scripts/check-airflow-fit.sh --write"
  echo "# Resolved from docker/requirements.in against"
  echo "# Airflow ${AIRFLOW_VERSION}'s constraints for Python ${PYTHON_VERSION}."
  grep -v '^#' "$work/resolved.txt"
} > "$work/requirements.txt"

if [[ "${1:-}" == "--write" ]]; then
  cp "$work/requirements.txt" "$LOCKED"
  echo "OK    wrote ${LOCKED} ($(grep -cv '^#' "$LOCKED") packages)"
elif ! diff -q "$LOCKED" "$work/requirements.txt" >/dev/null 2>&1; then
  echo "FAIL  ${LOCKED} is out of date; run: bash .github/scripts/check-airflow-fit.sh --write"
  diff "$LOCKED" "$work/requirements.txt" | head -20 || true
  exit 1
fi

echo "OK    Cosmos fits Airflow ${AIRFLOW_VERSION} (Python ${PYTHON_VERSION}):"
grep -iE '^(apache-airflow|apache-airflow-providers-postgres|astronomer-cosmos|psycopg)==' "$work/requirements.txt" \
  | sed 's/^/      /'
