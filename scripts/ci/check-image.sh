#!/usr/bin/env bash
# Checks one built image of my pipeline, without starting Compose or signing in anywhere:
#   - Airflow 3.4.1, running as a non-root user
#   - Airflow's Python has Airflow and Cosmos only: dbt, dlt and the Snowflake connector
#     stay in their own environments (/opt/dbt-venv, /opt/pipeline-venv)
#   - my extract, load and orchestration commands import in the pipeline environment
#   - dbt's packages and manifest are baked in, so a running container never needs dbt Hub
#   - the DAG parses with no import errors and has a task per table and per dbt node
#   - the image says which version it is (CDEBITE_IMAGE_VERSION)
#   - it carries the Compose files and helper script my EC2 host unpacks at boot
#
#   bash scripts/ci/check-image.sh <image>          e.g. cdebite-airflow:local
#
# CI runs it on every pull request that touches the image, and on each platform's build
# before CD tags it. scripts/check-airflow-dag.sh runs it on my laptop's build.
set -uo pipefail

IMAGE=${1:?usage: bash scripts/ci/check-image.sh <image>}
EXPECTED_VERSION=${2:-}

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0

in_image() { docker run --rm --entrypoint bash "$IMAGE" -c "$1" 2>/dev/null; }

echo "== Image: $IMAGE"
docker image inspect "$IMAGE" >/dev/null 2>&1 || docker pull --quiet "$IMAGE" >/dev/null \
  || { fail "image available" "can't pull $IMAGE"; exit 1; }
info "platform" "$(docker image inspect "$IMAGE" --format '{{.Os}}/{{.Architecture}}')"
info "size" "$(docker image inspect "$IMAGE" --format '{{.Size}}' | awk '{printf "%.2f GB", $1/1e9}')"

v=$(in_image 'echo "$CDEBITE_IMAGE_VERSION"')
if [[ -n "$EXPECTED_VERSION" ]]; then
  [[ "$v" == "$EXPECTED_VERSION" ]] && ok "image version (CDEBITE_IMAGE_VERSION)" "$v" \
    || fail "image version (CDEBITE_IMAGE_VERSION)" "${v:-none}, expected $EXPECTED_VERSION"
else
  info "image version (CDEBITE_IMAGE_VERSION)" "${v:-none}"
fi
v=$(in_image 'airflow version')
[[ "$v" == "3.4.1" ]] && ok "Airflow version" "$v" || fail "Airflow version" "${v:-none}"
u=$(in_image 'id -u')
[[ -n "$u" && "$u" != "0" ]] && ok "runs as a non-root user" "uid $u" || fail "runs as a non-root user" "uid ${u:-?}"
v=$(in_image '$DBT_VENV/bin/dbt --version' | awk '/installed:/ {print $3; exit}')
[[ "$v" == 1.12.* ]] && ok "dbt in its own environment (/opt/dbt-venv)" "$v" || fail "dbt in its own environment (/opt/dbt-venv)" "${v:-none}"
in_image 'python -c "import dbt.version"' && fail "dbt kept out of Airflow's Python" "importable" || ok "dbt kept out of Airflow's Python"
v=$(in_image 'python -c "import cosmos; print(cosmos.__version__)"')
[[ -n "$v" ]] && ok "Cosmos in Airflow's Python" "$v" || fail "Cosmos in Airflow's Python"
in_image 'python -c "import dlt.common"' && fail "dlt kept out of Airflow's Python" "importable" || ok "dlt kept out of Airflow's Python"
in_image 'python -c "import snowflake.connector"' && fail "Snowflake connector kept out of Airflow's Python" "importable" || ok "Snowflake connector kept out of Airflow's Python"
v=$(in_image 'cd $CDEBITE_HOME && $PIPELINE_VENV/bin/python -c "import dlt, snowflake.connector as s, extract.registry, load.bronze, orchestration.run_audit; print(dlt.__version__, s.__version__)"')
[[ -n "$v" ]] && ok "dlt, connector and my commands in /opt/pipeline-venv" "$v" || fail "dlt, connector and my commands in /opt/pipeline-venv"
in_image 'python -c "import orchestration.runner"' && ok "the DAG's runner imports in Airflow's Python" || fail "the DAG's runner imports in Airflow's Python"
n=$(in_image 'ls $DBT_PROJECT_DIR/dbt_packages | wc -l')
[[ "${n:-0}" -ge 4 ]] && ok "dbt packages baked in" "$n packages" || fail "dbt packages baked in" "${n:-0}"
in_image 'test -s $DBT_PROJECT_DIR/target/manifest.json' && ok "dbt manifest baked in (Cosmos reads it)" || fail "dbt manifest baked in (Cosmos reads it)"
in_image 'cd $CDEBITE_HOME && test -s docker/compose.yaml && test -s docker/compose.host.yaml && test -s scripts/airflow-local.sh' \
  && ok "Compose files and helper baked in (the EC2 host unpacks them)" || fail "Compose files and helper baked in (the EC2 host unpacks them)"

# Parses the DAG folder the way the DAG processor does. Needs no database or credentials.
# The result is one marked JSON line, so log lines from Airflow or Cosmos can't get in its way.
raw=$(docker run --rm --entrypoint bash "$IMAGE" -c 'python - <<"EOF"
import json, logging, os
logging.disable(logging.CRITICAL)
from airflow.dag_processing.dagbag import DagBag
from orchestration.runner import registry_tables
bag = DagBag(os.environ["AIRFLOW__CORE__DAGS_FOLDER"])  # examples are off: AIRFLOW__CORE__LOAD_EXAMPLES=false
dag = bag.dags.get("cdebite_daily")  # get_dag() would look in the database; this container has none
ids = [t.task_id for t in dag.tasks] if dag else []
print("CDEBITE_DAGBAG=" + json.dumps({
    "errors": len(bag.import_errors),
    "messages": [str(m)[-600:] for m in bag.import_errors.values()],
    "dags": sorted(bag.dags),
    "tables": sum(len(t) for t in registry_tables().values()),
    "extract": sum(i.endswith(".extract") for i in ids),
    "dbt": sum(i.startswith("dbt.") for i in ids),
}))
EOF' 2>&1)
p=$(sed -n 's/^CDEBITE_DAGBAG=//p' <<<"$raw" | tail -1)
[[ "$p" == "{"* ]] || p='{}'
e=$(jq -r '.errors // "?"' <<<"$p" 2>/dev/null)
[[ "$e" == "0" ]] && ok "DAG folder parses with no import errors" "$(jq -r '.dags | join(" ")' <<<"$p")" \
  || fail "DAG folder parses with no import errors" "${e:-no output}"
if [[ "$e" != "0" ]]; then
  # Show why: the import errors if the parse ran, else the end of what Python printed.
  if [[ "$p" != "{}" ]]; then
    jq -r '.messages[]' <<<"$p" | sed 's/^/      /'
  else
    tail -25 <<<"$raw" | sed 's/^/      /'
  fi
fi
t=$(jq -r '.tables // 0' <<<"$p" 2>/dev/null)
n=$(jq -r '.extract // 0' <<<"$p" 2>/dev/null)
[[ "$n" -gt 0 && "$n" == "$t" ]] && ok "one extract task per table in config/sources.yml" "$n" \
  || fail "one extract task per table in config/sources.yml" "$n of $t"
n=$(jq -r '.dbt // 0' <<<"$p" 2>/dev/null)
[[ "$n" -gt 40 ]] && ok "a task per dbt model and test (Cosmos)" "$n tasks" || fail "a task per dbt model and test (Cosmos)" "$n"

echo
if [[ "$FAILED" == 0 ]]; then
  echo "IMAGE OK: $IMAGE"
  exit 0
fi
echo "IMAGE CHECK FAILED: $IMAGE"
exit 1
