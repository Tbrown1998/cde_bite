#!/usr/bin/env bash
# CDEBite check: the daily Airflow DAG runs my whole pipeline from my image. Three sizes,
# so I only pay for the long one once, at the end:
#
#   --quick  (default, about 3 minutes once the image is cached, 10 to 15 the first time)
#     - the image builds: Airflow 3.4.1 as a non-root user, only Airflow and Cosmos in
#       Airflow's Python, dlt and the Snowflake connector in /opt/pipeline-venv, dbt in
#       /opt/dbt-venv, dbt packages and manifest baked in
#     - Docker Compose starts Postgres and the four Airflow services, all healthy, with the
#       UI reachable only from this machine, and the per-source pools exist
#     - the DAG parses with no errors: 02:00 Lisbon, one run at a time, no catchup, retries,
#       extract, branch and load tasks for every table in config/sources.yml, and a task per
#       dbt model and test
#   --smoke  (quick, plus about 2 minutes)
#     - from inside the scheduler container, the pipeline commands extract and load one
#       small table (a Google sheet) and dbt signs in to Snowflake. Proves the credentials
#       and the three environments work without a full run.
#   --full   (quick, plus 45 to 60 minutes; run once when the work is done)
#     - a full run is green, writes its row to AUDIT.PIPELINE_RUNS and its files to
#       AUDIT.FILE_LOADS, and posts a run summary to Slack
#     - a second run on the same day leaves every gold table exactly as it was
#     - a forced failure (one sheet's extract) fails at once, posts an alert to Slack, stops
#       dbt from building, and is recorded as FAILED with that one task
#
# Run from anywhere inside the repo:  bash scripts/check-airflow-dag.sh [--quick|--smoke|--full]
# Needs: aws sso login as my admin role, Docker, uv, jq, a filled-in .env. Leaves Airflow
# running at the end: bash scripts/airflow-local.sh down stops it.
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
DAG=cdebite_daily
IMAGE=cdebite-airflow:local
RUN_TIMEOUT_MIN=60
MODE=quick
case "${1:---quick}" in
  --quick) MODE=quick ;;
  --smoke) MODE=smoke ;;
  --full)  MODE=full ;;
  *) echo "usage: bash scripts/check-airflow-dag.sh [--quick|--smoke|--full]"; exit 2 ;;
esac
SMOKE_SOURCE=sheets
SMOKE_TABLE=marketing_campaigns_promos
DRILL_TABLE="$SMOKE_SOURCE.$SMOKE_TABLE"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
ROOT=$(pwd)
WORK="$ROOT/airflow/logs/checks/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$WORK"

AF() { bash "$ROOT/scripts/airflow-local.sh" airflow "$@" 2>/dev/null; }
DC() { bash "$ROOT/scripts/airflow-local.sh" compose "$@"; }
in_image() { docker run --rm --entrypoint bash "$IMAGE" -c "$1" 2>/dev/null; }

# Waits for a run to finish and prints its state.
wait_run() {
  local run_id=$1 state="" i
  for ((i = 0; i < RUN_TIMEOUT_MIN * 6; i++)); do
    state=$(AF dags list-runs "$DAG" -o json | jq -r --arg r "$run_id" '.[] | select(.run_id == $r) | .state')
    [[ "$state" == "success" || "$state" == "failed" ]] && break
    sleep 10
  done
  echo "$state"
}
# Task states of a run, counted: "success=120 failed=0 ..."
task_counts() {
  AF tasks states-for-dag-run "$DAG" "$1" -o json \
    | jq -r '[.[].state] | group_by(.) | map("\(.[0])=\(length)") | join(" ")'
}
task_state() {
  AF tasks states-for-dag-run "$DAG" "$1" -o json \
    | jq -r --arg t "$2" --arg m "${3:-}" '.[] | select(.task_id == $t and ((.map_index // "") | tostring) == $m) | .state'
}
# Did any task of the run log a Slack message that Slack accepted?
slack_sent() {
  DC exec -T airflow-scheduler bash -c \
    "grep -rl 'Slack alert sent (HTTP 200)' '/opt/airflow/logs/dag_id=$DAG/run_id=$1/$2' 2>/dev/null | head -1"
}
duration() {
  AF dags list-runs "$DAG" -o json | jq -r --arg r "$1" '.[] | select(.run_id == $r)
    | ((.end_date | sub("\\.[0-9]+";"") | sub("\\+00:00$";"Z") | fromdate) - (.start_date | sub("\\.[0-9]+";"") | sub("\\+00:00$";"Z") | fromdate)) | "\(. / 60 | floor) min \(. % 60) s"'
}

echo "CDEBite Airflow check: $MODE"
echo "== Tools and sign-ins"
[[ -f .env ]] && ok ".env present" || { fail ".env present" "cp .env.example .env and fill it in"; exit 1; }
set -a; source .env; set +a
# AWS_PROFILE comes from .env, so a new terminal doesn't need it exported.
caller=$(aws sts get-caller-identity --query Arn --output text 2>"$WORK/aws.err")
[[ -n "$caller" ]] && ok "AWS session" "${AWS_PROFILE:-default profile}: ${caller##*/}" \
  || { fail "AWS session" "profile ${AWS_PROFILE:-default}: $(tail -1 "$WORK/aws.err")"; exit 1; }
for t in docker jq uv; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done
v=$(docker version --format '{{.Server.Version}}' 2>/dev/null)
[[ "$v" =~ ^[0-9] ]] && ok "Docker engine reachable" "$v" \
  || { fail "Docker engine reachable" "start Docker Desktop and turn on WSL integration for this distro"; exit 1; }
v=$(docker compose version --short 2>/dev/null)
[[ "$v" =~ ^v?[0-9] ]] && ok "Docker Compose v2" "$v" || { fail "Docker Compose v2"; exit 1; }
export DBT_TARGET="${DBT_TARGET:-dev}" DBT_DEV_NAME="${DBT_DEV_NAME:-TOSIN}"
info "dbt target the DAG builds" "$DBT_TARGET"

echo "== Image"
if bash scripts/airflow-local.sh up > "$WORK/up.log" 2>&1; then
  ok "image built and Airflow started" "log: ${WORK#"$ROOT"/}/up.log"
else
  fail "image built and Airflow started" "see ${WORK#"$ROOT"/}/up.log"; tail -20 "$WORK/up.log"; exit 1
fi
size=$(docker image inspect "$IMAGE" --format '{{.Size}}' | awk '{printf "%.2f GB", $1/1e9}')
info "image size" "$size"
v=$(in_image 'airflow version')
[[ "$v" == "3.4.1" ]] && ok "Airflow version" "$v" || fail "Airflow version" "$v"
u=$(in_image 'id -u')
[[ -n "$u" && "$u" != "0" ]] && ok "runs as a non-root user" "uid $u" || fail "runs as a non-root user" "uid $u"
v=$(in_image '$DBT_VENV/bin/dbt --version' | awk '/installed:/ {print $3; exit}')
[[ "$v" == 1.12.* ]] && ok "dbt in its own environment (/opt/dbt-venv)" "$v" || fail "dbt in its own environment (/opt/dbt-venv)" "$v"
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

echo "== Docker Compose"
for s in postgres airflow-apiserver airflow-scheduler airflow-dag-processor airflow-triggerer; do
  h=$(DC ps --format json "$s" 2>/dev/null | jq -rs '.[0].Health // .[0].State')
  [[ "$h" == "healthy" ]] && ok "$s" "$h" || fail "$s" "${h:-not running}"
done
p=$(DC port airflow-apiserver 8080 2>/dev/null)
[[ "$p" == 127.0.0.1:* ]] && ok "UI only on this machine" "$p" || fail "UI only on this machine" "$p"
h=$(curl -fsS http://localhost:8080/api/v2/monitor/health 2>/dev/null | jq -r '.metadatabase.status + "/" + .scheduler.status')
[[ "$h" == "healthy/healthy" ]] && ok "UI health (database/scheduler)" "$h" || fail "UI health (database/scheduler)" "$h"

echo "== DAG"
for i in $(seq 1 12); do AF dags list -o json | jq -e --arg d "$DAG" 'any(.[]; .dag_id == $d)' >/dev/null && break; sleep 5; done
e=$(AF dags list-import-errors -o json | jq 'length' 2>/dev/null)
[[ "${e:-0}" == "0" ]] && ok "no DAG import errors" || fail "no DAG import errors" "$e"
d=$(AF dags details "$DAG" -o json | jq -c '.[0] // .')
# catchup, time zone and retries aren't in `dags details`, so read them from the parsed DAG.
p=$(DC exec -T airflow-scheduler python -c '
import json, logging, os
logging.disable(logging.CRITICAL)
from airflow.dag_processing.dagbag import DagBag
d = DagBag(os.environ["AIRFLOW__CORE__DAGS_FOLDER"]).get_dag("cdebite_daily")
tz = getattr(d.timetable, "_timezone", None)
print(json.dumps({"catchup": d.catchup, "timezone": getattr(tz, "name", str(tz)),
                  "retries": d.default_args.get("retries")}))' 2>/dev/null | tail -1)
sched="$(jq -r '.timetable_summary' <<<"$d") $(jq -r '.timezone' <<<"$p")"
[[ "$sched" == "0 2 * * * Europe/Lisbon" ]] && ok "schedule" "$sched" || fail "schedule" "$sched"
[[ $(jq -r '.max_active_runs' <<<"$d") == "1" ]] && ok "one run at a time" || fail "one run at a time" "$(jq -r '.max_active_runs' <<<"$d")"
[[ $(jq -r '.catchup' <<<"$p") == "false" ]] && ok "no catchup of missed days" || fail "no catchup of missed days" "$(jq -r '.catchup' <<<"$p")"
[[ $(jq -r '.retries' <<<"$p") == "2" ]] && ok "tasks retry twice by default" || fail "tasks retry twice by default" "$(jq -r '.retries' <<<"$p")"
tables=$(in_image 'python -c "from orchestration.runner import registry_tables as r; print(sum(len(t) for t in r().values()))"')
tasks=$(AF tasks list "$DAG")
for kind in extract new_rows load nothing_new; do
  n=$(grep -c "\.$kind\$" <<<"$tasks")
  [[ "$n" == "$tables" ]] && ok "one $kind task per table" "$n" || fail "one $kind task per table" "$n of ${tables:-?}"
done
n=$(grep -c '^dbt\.' <<<"$tasks")
[[ "$n" -gt 40 ]] && ok "a task per dbt model and test (Cosmos)" "$n tasks" || fail "a task per dbt model and test (Cosmos)" "$n"
pools=$(AF pools list -o json | jq -r '[.[] | select(.pool | startswith("dlt_")) | "\(.pool)=\(.slots)"] | sort | join(" ")')
[[ "$pools" == "dlt_bootcamp_s3=1 dlt_sheets=1 dlt_supabase=1" ]] && ok "one-slot pool per source" "$pools" || fail "one-slot pool per source" "${pools:-none}"

finish() {
  echo
  if [[ "$FAILED" == 0 ]]; then
    echo "ALL OK ($MODE). UI: http://localhost:8080"
    [[ "$MODE" != full ]] && echo "When the work is done, run the full check once: bash scripts/check-airflow-dag.sh --full"
    exit 0
  fi
  echo "Some checks FAILED. Fix them and run this again. Run logs: bash scripts/airflow-local.sh logs"
  exit 1
}

if [[ "$MODE" == quick ]]; then finish; fi

if [[ "$MODE" == smoke ]]; then
  echo "== Smoke: one table through the pipeline commands, inside the scheduler container"
  PIPE=(bash "$ROOT/scripts/airflow-local.sh" compose exec -T -w /opt/cde_bite airflow-scheduler)
  SMOKE_RUN="check__smoke_$(date -u +%Y%m%dT%H%M%S)"
  if out=$("${PIPE[@]}" bash -c '"$PIPELINE_VENV/bin/python" "$@"' _ -m extract run "$SMOKE_SOURCE" --tables "$SMOKE_TABLE" --json 2>"$WORK/smoke_extract.log" | tail -1) \
    && rows=$(jq -r '[.rows[]] | add // 0' <<<"$out"); then
    ok "extract $DRILL_TABLE to landing" "$rows rows"
  else
    fail "extract $DRILL_TABLE to landing" "see ${WORK#"$ROOT"/}/smoke_extract.log"
  fi
  if out=$("${PIPE[@]}" bash -c '"$PIPELINE_VENV/bin/python" "$@"' _ -m load run "$SMOKE_SOURCE" --tables "$SMOKE_TABLE" --run-id "$SMOKE_RUN" --json 2>"$WORK/smoke_load.log" | tail -1) \
    && files=$(jq -r '[.tables[].files_loaded] | add // 0' <<<"$out"); then
    ok "load it into bronze" "$files file(s), run id $SMOKE_RUN"
  else
    fail "load it into bronze" "see ${WORK#"$ROOT"/}/smoke_load.log"
  fi
  if "${PIPE[@]}" bash -c 'DBT_LOG_PATH=/tmp/dbt-smoke DBT_TARGET_PATH=/tmp/dbt-smoke $DBT_VENV/bin/dbt debug --project-dir $DBT_PROJECT_DIR --profiles-dir $DBT_PROFILES_DIR' > "$WORK/smoke_dbt.log" 2>&1; then
    ok "dbt signs in to Snowflake from the container" "target $DBT_TARGET"
  else
    fail "dbt signs in to Snowflake from the container" "see ${WORK#"$ROOT"/}/smoke_dbt.log"
  fi
  finish
fi

AF dags unpause "$DAG" >/dev/null && ok "DAG unpaused for the check"

RUN1="check__$(date -u +%Y%m%dT%H%M%S)_1"
RUN2="check__$(date -u +%Y%m%dT%H%M%S)_2"
DRILL="check__$(date -u +%Y%m%dT%H%M%S)_drill"
CHECK=(uv run --no-sync python scripts/check_airflow.py)
eval "$(aws configure export-credentials --format env)"
export SNOWFLAKE_USER=LAPTOP_ADMIN

echo "== Run 1: full run (about 10 to 15 minutes)"
AF dags trigger "$DAG" --run-id "$RUN1" >/dev/null
s=$(wait_run "$RUN1")
[[ "$s" == "success" ]] && ok "run 1 is green" "$(duration "$RUN1")" || fail "run 1 is green" "${s:-timed out}"
info "task states" "$(task_counts "$RUN1")"
n=$(AF tasks states-for-dag-run "$DAG" "$RUN1" -o json | jq '[.[] | select((.task_id | endswith(".extract")) and .state == "success")] | length')
[[ "$n" == "$tables" ]] && ok "every table extracted" "$n" || fail "every table extracted" "$n of $tables"
"${CHECK[@]}" run "$RUN1" SUCCESS || FAILED=1
[[ -n "$(slack_sent "$RUN1" task_id=finish_run)" ]] && ok "run summary posted to Slack" || fail "run summary posted to Slack" "see the finish_run log"
"${CHECK[@]}" fingerprint "$WORK/gold_after_run1.json" || FAILED=1

echo "== Run 2: the same day again (gold must not change)"
AF dags trigger "$DAG" --run-id "$RUN2" >/dev/null
s=$(wait_run "$RUN2")
[[ "$s" == "success" ]] && ok "run 2 is green" "$(duration "$RUN2")" || fail "run 2 is green" "${s:-timed out}"
"${CHECK[@]}" run "$RUN2" SUCCESS || FAILED=1
n=$(AF tasks states-for-dag-run "$DAG" "$RUN2" -o json | jq '[.[] | select((.task_id | endswith(".nothing_new")) and .state == "success")] | length')
info "tables with nothing new, load skipped by the branch" "$n"
"${CHECK[@]}" compare "$WORK/gold_after_run1.json" || FAILED=1

echo "== Drill: a forced failure in the $DRILL_TABLE extract"
AF dags trigger "$DAG" --run-id "$DRILL" --conf "{\"fail_extract_of\": \"$DRILL_TABLE\"}" >/dev/null
s=$(wait_run "$DRILL")
[[ "$s" == "failed" ]] && ok "drill run failed" "$(duration "$DRILL")" || fail "drill run failed" "$s"
st=$(task_state "$DRILL" "$DRILL_TABLE.extract")
[[ "$st" == "failed" ]] && ok "that extract failed (no retries for the drill)" "$st" || fail "that extract failed (no retries for the drill)" "$st"
st=$(task_state "$DRILL" "$DRILL_TABLE.load")
[[ "$st" == "upstream_failed" ]] && ok "its load never ran" "$st" || fail "its load never ran" "$st"
st=$(task_state "$DRILL" dbt.dbt_producer_watcher)
[[ "$st" == "upstream_failed" ]] && ok "dbt never started" "$st" || fail "dbt never started" "$st"
[[ -n "$(slack_sent "$DRILL" "task_id=$DRILL_TABLE.extract")" ]] && ok "failure alert posted to Slack" || fail "failure alert posted to Slack" "see the extract log"
[[ -n "$(slack_sent "$DRILL" task_id=finish_run)" ]] && ok "failed run summary posted to Slack"  || fail "failed run summary posted to Slack"
st=$(task_state "$DRILL" finish_run)
[[ "$st" == "success" ]] && ok "finish_run still ran (teardown)" || fail "finish_run still ran (teardown)" "$st"
"${CHECK[@]}" drill "$DRILL" || FAILED=1

AF dags pause "$DAG" >/dev/null && info "DAG paused again" "unpause it in the UI when you want the 02:00 runs"
echo "  Look in #cdebite-alerts: two green summaries, one red alert and one red summary."

finish
