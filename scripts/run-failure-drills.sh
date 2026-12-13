#!/usr/bin/env bash
# CDEBite failure drills: I break my production pipeline on purpose, one thing at a time,
# and check that it fails the way I designed it to, tells me on Slack, and recovers.
# Runs against the private EC2 host, so the runtime must be on.
#
#   stale_data      a run whose loads are skipped, with the freshness limits cut to one
#                   minute: check_freshness fails, dbt never builds gold, Slack alert
#   bad_credential  a run where the bootcamp_s3.app_events extract signs in with a broken
#                   secret key: S3 refuses it, the task tries 3 times (2 retries), alerts,
#                   and the other tables still extract and load
#   failing_test    a run where one dbt test on silver refunds fails: dbt skips the gold
#                   models built from it (they keep their last good version), the failing
#                   rows are stored in Snowflake, Slack alert
#   backfill        an Airflow backfill of a past day (the day before the host's first
#                   run) succeeds and leaves every gold table exactly as it was
#   terminate       I terminate the host instance (as Spot would): Auto Scaling launches a
#                   new one, it backs up on the way down, the new one attaches the same data
#                   volume and keeps every run, and both post to Slack
#   restore         the newest backup in S3 (the one the old host took as it stopped)
#                   restores into a throwaway Postgres and matches the live database
#
# Run from anywhere inside the repo:
#   bash scripts/run-failure-drills.sh                  all six, in the order above (40 to 60 min)
#   bash scripts/run-failure-drills.sh terminate restore    only these
# Needs: aws sso login as my admin role, jq, uv. The runtime on and the host up
# (bash scripts/airflow-host.sh status). Every run it starts is named drill_<name>__<time>.
set -uo pipefail

ok()   { printf "  %-64s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-64s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; DRILL_FAILED=1; }
info() { printf "  %-64s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
DRILL_FAILED=0
REGION=eu-central-1
GROUP=cdebite-airflow-host
VOLUME_NAME=cdebite-airflow-postgres
DAG=cdebite_daily
RUN_TIMEOUT_MIN=45
ALL=(stale_data bad_credential failing_test backfill terminate restore)
DRILLS=("$@")
[[ ${#DRILLS[@]} == 0 ]] && DRILLS=("${ALL[@]}")
for d in "${DRILLS[@]}"; do
  [[ " ${ALL[*]} " == *" $d "* ]] || { echo "unknown drill $d (choose from: ${ALL[*]})"; exit 2; }
done

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
ROOT=$(pwd)
WORK="$ROOT/airflow/logs/drills/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$WORK"
if [[ -z "${AWS_PROFILE:-}" && -f .env ]]; then
  p=$(sed -n 's/^AWS_PROFILE=//p' .env | tail -1 | tr -d '"'); [[ -n "$p" ]] && export AWS_PROFILE="$p"
fi
export AWS_REGION=$REGION AWS_DEFAULT_REGION=$REGION
HOST=(bash "$ROOT/scripts/airflow-host.sh")
on_host() { "${HOST[@]}" run "$1" 2>/dev/null; }
AF() { "${HOST[@]}" airflow "$@" 2>/dev/null; }

# ---- helpers ---------------------------------------------------------------------------

instance_in_service() {
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$GROUP" \
    --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId | [0]' --output text 2>/dev/null
}

run_state() {
  AF dags list-runs "$DAG" -o json | jq -r --arg r "$1" '.[] | select(.run_id == $r) | .state'
}

# Waits for a run to finish; prints its final state (or "timed out").
wait_run() {
  local run_id=$1 state="" i
  for ((i = 0; i < RUN_TIMEOUT_MIN * 2; i++)); do
    state=$(run_state "$run_id")
    [[ "$state" == "success" || "$state" == "failed" ]] && { echo "$state"; return; }
    sleep 30
  done
  echo "timed out (${state:-no state})"
}

# Waits until no run of the DAG is queued or running, so a drill never overlaps a run.
wait_idle() {
  local busy i
  for ((i = 0; i < RUN_TIMEOUT_MIN * 2; i++)); do
    busy=$(AF dags list-runs "$DAG" -o json | jq -r '[.[] | select(.state == "running" or .state == "queued")] | map(.run_id) | join(", ")')
    [[ -z "$busy" ]] && return 0
    (( i == 0 )) && info "waiting for the run in progress to finish" "$busy"
    sleep 30
  done
  fail "no run in progress" "still busy: $busy"
  return 1
}

# Every task of a run as "task_id state" lines. Filtered on the host: the full JSON is
# longer than one Run Command output.
run_states() {
  on_host "bash /opt/cdebite/scripts/airflow-local.sh airflow tasks states-for-dag-run $DAG '$1' -o json 2>/dev/null \
    | python3 -c 'import json, sys; [print(t[\"task_id\"], t[\"state\"] or \"none\") for t in json.load(sys.stdin)]'" > "$WORK/$1.states"
}
state_of() { awk -v t="$2" '$1 == t { print $2 }' "$WORK/$1.states"; }
count_states() { # count_states <run_id> <task_id regex> <state>
  R="$2" awk -v s="$3" '$1 ~ ENVIRON["R"] && $2 == s { n++ } END { print n + 0 }' "$WORK/$1.states"
}
expect_state() { # expect_state <run_id> <task_id> <state> <what it proves>
  local st
  st=$(state_of "$1" "$2")
  [[ "$st" == "$3" ]] && ok "$4" "$2 $st" || fail "$4" "$2 ${st:-missing}, expected $3"
}

# Task logs live on the data volume: /data/airflow/logs/dag_id=.../run_id=.../task_id=.../attempt=N.log
task_logs() { echo "/data/airflow/logs/dag_id=$DAG/run_id=$1/task_id=$2"; }
attempts() { on_host "ls '$(task_logs "$1" "$2")' 2>/dev/null | grep -c '^attempt='"; }
log_has() { # log_has <run_id> <task_id> <extended regex>
  [[ -n "$(on_host "grep -rlE -- '$3' '$(task_logs "$1" "$2")' 2>/dev/null | head -1")" ]]
}
expect_slack() { # expect_slack <run_id> <task_id> <what>
  log_has "$1" "$2" 'Slack alert sent \(HTTP 200\)' && ok "$3" "Slack accepted it" || fail "$3" "no 'Slack alert sent' in $2's log"
}

trigger_drill() { # trigger_drill <drill> -> run id
  local run_id
  run_id="drill_${1}__$(date -u +%Y%m%dT%H%M%S)"
  AF dags trigger "$DAG" --run-id "$run_id" --conf "{\"drill\": \"$1\"}" >/dev/null || return 1
  echo "$run_id"
}

snowflake() { uv run --no-sync python scripts/check_airflow.py "$@" || { FAILED=1; DRILL_FAILED=1; }; }

declare -A RESULT
begin() { DRILL_FAILED=0; echo; echo "== Drill: $1 ($(date -u +%H:%M) UTC)"; }
end() { [[ "$DRILL_FAILED" == 0 ]] && RESULT[$1]="PASSED" || RESULT[$1]="FAILED"; }

# ---- the drills ------------------------------------------------------------------------

drill_stale_data() {
  begin stale_data
  wait_idle || { end stale_data; return; }
  local run; run=$(trigger_drill stale_data) || { fail "drill run triggered"; end stale_data; return; }
  info "triggered, waiting (about 8 minutes: freshness retries once)" "$run"
  local s; s=$(wait_run "$run")
  [[ "$s" == "failed" ]] && ok "the run failed, as it should" || fail "the run failed, as it should" "$s"
  run_states "$run"
  local loads; loads=$(count_states "$run" '\.load$' skipped)
  (( loads > 0 && $(count_states "$run" '\.load$' success) == 0 )) && ok "every load skipped (the 'stopped delivering' failure)" "$loads skipped" \
    || fail "every load skipped (the 'stopped delivering' failure)" "$loads skipped"
  expect_state "$run" check_freshness failed "the freshness check caught the stale sources"
  log_has "$run" check_freshness "stale or unreadable sources" && ok "its error names the stale sources" \
    || fail "its error names the stale sources" "see the check_freshness log"
  [[ "$(attempts "$run" check_freshness)" == 2 ]] && ok "it tried twice (1 retry) before giving up" || fail "it tried twice (1 retry) before giving up" "$(attempts "$run" check_freshness) attempts"
  expect_state "$run" dbt.dbt_producer_watcher upstream_failed "dbt never built gold on stale data"
  expect_slack "$run" check_freshness "failure alert posted to Slack"
  expect_state "$run" finish_run success "finish_run still recorded the run (teardown)"
  expect_slack "$run" finish_run "red run summary posted to Slack"
  snowflake failed-run "$run" check_freshness
  end stale_data
}

drill_bad_credential() {
  begin bad_credential
  wait_idle || { end bad_credential; return; }
  local run; run=$(trigger_drill bad_credential) || { fail "drill run triggered"; end bad_credential; return; }
  info "triggered, waiting (about 10 minutes: 3 tries, 2 and 4 min apart)" "$run"
  local s; s=$(wait_run "$run")
  [[ "$s" == "failed" ]] && ok "the run failed, as it should" || fail "the run failed, as it should" "$s"
  run_states "$run"
  local t=bootcamp_s3.app_events.extract
  expect_state "$run" "$t" failed "the extract with the broken secret failed"
  [[ "$(attempts "$run" "$t")" == 3 ]] && ok "it tried 3 times (2 retries) before alerting" || fail "it tried 3 times (2 retries) before alerting" "$(attempts "$run" "$t") attempts"
  log_has "$run" "$t" 'SignatureDoesNotMatch|signature we calculated|InvalidAccessKeyId|AccessDenied|Forbidden' \
    && ok "the error is S3 refusing the credential" || fail "the error is S3 refusing the credential" "see the $t log"
  expect_state "$run" bootcamp_s3.driver_gps_pings.extract success "the other table of that source still extracted"
  local other; other=$(count_states "$run" '^(supabase|sheets)\..*\.extract$' success)
  (( other == 10 )) && ok "the other sources' extracts all succeeded" "$other of 10" || fail "the other sources' extracts all succeeded" "$other of 10"
  (( $(count_states "$run" '\.load$' success) > 0 )) && ok "their loads ran (one bad source doesn't stop the rest)" "$(count_states "$run" '\.load$' success) loads" \
    || fail "their loads ran (one bad source doesn't stop the rest)"
  expect_state "$run" dbt.dbt_producer_watcher upstream_failed "dbt waited: gold isn't built with a source missing"
  expect_slack "$run" "$t" "failure alert posted to Slack"
  expect_slack "$run" finish_run "red run summary posted to Slack"
  snowflake failed-run "$run" "$t"
  end bad_credential
}

drill_failing_test() {
  begin failing_test
  wait_idle || { end failing_test; return; }
  local run; run=$(trigger_drill failing_test) || { fail "drill run triggered"; end failing_test; return; }
  info "triggered, waiting (about 12 minutes: a full run, the test retries once)" "$run"
  local s; s=$(wait_run "$run")
  [[ "$s" == "failed" ]] && ok "the run failed, as it should" || fail "the run failed, as it should" "$s"
  run_states "$run"
  expect_state "$run" dbt.int_refunds__current.run success "silver refunds built"
  expect_state "$run" dbt.int_refunds__current.test failed "its tests failed (the drill test)"
  log_has "$run" dbt.int_refunds__current.test "assert_refunds_failure_drill_is_off" && ok "the failing test is named in the log" \
    || fail "the failing test is named in the log" "see dbt.int_refunds__current.test"
  expect_state "$run" dbt.fct_refunds.run upstream_failed "gold fct_refunds not rebuilt on it"
  expect_state "$run" dbt.fct_orders.run upstream_failed "gold fct_orders not rebuilt on it"
  expect_state "$run" dbt.fct_payments.run success "the rest of gold still built (fct_payments)"
  expect_slack "$run" dbt.int_refunds__current.test "failure alert posted to Slack"
  expect_slack "$run" finish_run "red run summary posted to Slack"
  snowflake failed-run "$run" dbt.int_refunds__current.test
  snowflake stored-failures assert_refunds_failure_drill_is_off
  end failing_test
}

drill_backfill() {
  begin backfill
  wait_idle || { end backfill; return; }
  # The day before the first run this Airflow has: a day it has never run.
  local first day run s
  first=$(AF dags list-runs "$DAG" -o json | jq -r '[.[] | select(.logical_date != "") | .logical_date[0:10]] | min // empty')
  day=$(date -u -d "${first:-$(date -u +%F)} -1 day" +%F)
  info "backfilling $day (the host's first run is ${first:-today})"
  snowflake fingerprint "$WORK/gold-before-backfill.json"
  AF backfill create --dag-id "$DAG" --from-date "${day}T00:00:00+00:00" --to-date "${day}T23:59:59+00:00" \
    --reprocess-behavior none > "$WORK/backfill.out" \
    && ok "backfill created" || { fail "backfill created" "$(tail -3 "$WORK/backfill.out")"; end backfill; return; }
  for _ in $(seq 1 20); do
    run=$(AF dags list-runs "$DAG" -o json | jq -r --arg d "$day" '.[] | select((.run_id | startswith("backfill__")) and (.logical_date | startswith($d))) | .run_id' | head -1)
    [[ -n "$run" ]] && break
    sleep 15
  done
  [[ -n "$run" ]] && info "backfill run" "$run" || { fail "backfill run appeared" "none for $day"; end backfill; return; }
  s=$(wait_run "$run")
  [[ "$s" == "success" ]] && ok "the backfill run is green" "$run" || fail "the backfill run is green" "$s"
  snowflake run "$run" SUCCESS
  snowflake compare "$WORK/gold-before-backfill.json"
  end backfill
}

drill_terminate() {
  begin terminate
  wait_idle || { end terminate; return; }
  local old vol runs_before newest_before t0 new i st runs_after newest_after
  old=$(instance_in_service)
  [[ "$old" == i-* ]] || { fail "a host to terminate" "none in service"; end terminate; return; }
  vol=$(aws ec2 describe-volumes --filters Name=tag:Name,Values="$VOLUME_NAME" --query 'Volumes[0].VolumeId' --output text)
  runs_before=$(on_host "docker exec cdebite-postgres-1 psql -U airflow -d airflow -Atc 'select count(*) from dag_run'")
  newest_before=$(on_host "docker exec cdebite-postgres-1 psql -U airflow -d airflow -Atc 'select run_id from dag_run order by start_date desc nulls last limit 1'")
  info "before: $old holds $vol" "$runs_before runs, newest $newest_before"
  t0=$(date -u +%s)
  aws ec2 terminate-instances --instance-ids "$old" >/dev/null && info "terminated $old (as a Spot interruption would)" \
    || { fail "terminate $old"; end terminate; return; }

  for ((i = 0; i < 60; i++)); do
    new=$(instance_in_service)
    [[ "$new" == i-* && "$new" != "$old" ]] && break
    sleep 15
  done
  [[ "$new" == i-* && "$new" != "$old" ]] && ok "Auto Scaling launched a replacement" "$new after $(( ($(date -u +%s) - t0) / 60 )) min" \
    || { fail "Auto Scaling launched a replacement" "none in 15 minutes"; end terminate; return; }
  for ((i = 0; i < 60; i++)); do
    st=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$new" --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null)
    [[ "$st" == "Online" ]] && st=$(on_host "systemctl is-active cdebite.service")
    [[ "$st" == active ]] && break
    sleep 20
  done
  [[ "$st" == active ]] && ok "the new host booted Airflow" "$(( ($(date -u +%s) - t0) / 60 )) min after the terminate" \
    || { fail "the new host booted Airflow" "${st:-?}: bash scripts/airflow-host.sh boot-log"; end terminate; return; }

  # Only the lines that matter: a Run Command output is cut at 24,000 characters.
  local boot; boot=$(on_host "journalctl -u cdebite.service --no-pager -o cat -b | grep -E 'cdebite-host: ' | tail -40")
  echo "$boot" > "$WORK/terminate-boot.log"
  grep -q "attaching $vol" <<<"$boot" && ok "it attached the same data volume" "$vol" || fail "it attached the same data volume" "see $WORK/terminate-boot.log"
  grep -q "formatting" <<<"$boot" && fail "it did not format the volume" "it formatted it!" || ok "it did not format the volume (data kept)"
  grep -q "Slack notice sent: up and running" <<<"$boot" && ok "it posted 'up and running' to Slack" || fail "it posted 'up and running' to Slack" "see the boot log"
  runs_after=$(on_host "docker exec cdebite-postgres-1 psql -U airflow -d airflow -Atc 'select count(*) from dag_run'")
  newest_after=$(on_host "docker exec cdebite-postgres-1 psql -U airflow -d airflow -Atc 'select run_id from dag_run order by start_date desc nulls last limit 1'")
  [[ "$runs_after" =~ ^[0-9]+$ && "$runs_after" -ge "$runs_before" ]] && ok "every run is still there" "$runs_before before, $runs_after after" \
    || fail "every run is still there" "$runs_before before, ${runs_after:-?} after"
  [[ "$newest_after" == "$newest_before" ]] && ok "same newest run" "$newest_after" || info "newest run" "$newest_after (a new run started since)"

  local day key
  day=$(date -u +%Y/%m/%d)
  key=$(aws s3api list-objects-v2 --bucket "$(ops_bucket)" --prefix "airflow/pg_dump/$day/" \
    --query "Contents[?contains(Key, '$old')].Key | [-1]" --output text 2>/dev/null)
  [[ -n "$key" && "$key" != None ]] && ok "the old host backed up as it stopped" "${key##*/}" || fail "the old host backed up as it stopped" "no dump with $old in its name today"
  end terminate
}

ops_bucket() {
  aws s3api list-buckets --query 'Buckets[?starts_with(Name, `cdebite-ops-`)].Name | [0]' --output text
}

drill_restore() {
  begin restore
  local out
  out=$("${HOST[@]}" restore-test 2>&1)
  echo "$out" > "$WORK/restore.log"
  sed 's/^/      /' <<<"$out" | grep -E 'restoring|table|dag_run|task_instance|log |newest|passed|FAILED' | head -12
  grep -q "restore test passed" <<<"$out" && ok "the newest backup restores and matches the live database" \
    || fail "the newest backup restores and matches the live database" "see $WORK/restore.log"
  end restore
}

# ---- run ---------------------------------------------------------------------------------

echo "CDEBite failure drills: ${DRILLS[*]}"
echo "== Before: the production host is healthy"
if bash scripts/check-production-host.sh > "$WORK/preflight.log" 2>&1; then
  ok "check-production-host.sh" "ALL OK"
else
  fail "check-production-host.sh" "see $WORK/preflight.log"
  grep FAIL "$WORK/preflight.log" | head -5
  echo; echo "STOPPED: fix the host first."; exit 1
fi
command -v uv >/dev/null || { fail "uv installed (for the Snowflake checks)"; exit 1; }
eval "$(aws configure export-credentials --format env)"
set -a; source .env; set +a
export SNOWFLAKE_USER=LAPTOP_ADMIN DBT_TARGET=prod

for d in "${DRILLS[@]}"; do
  "drill_$d"
  # SSO credentials last an hour once exported; refresh them for the Snowflake checks.
  eval "$(aws configure export-credentials --format env)"
done

if [[ " ${DRILLS[*]} " == *" terminate "* ]]; then
  echo
  echo "== After: the replacement host passes the full host check"
  if bash scripts/check-production-host.sh > "$WORK/after.log" 2>&1; then
    ok "check-production-host.sh on the new instance" "ALL OK"
  else
    fail "check-production-host.sh on the new instance" "see $WORK/after.log"
    grep FAIL "$WORK/after.log" | head -5
  fi
fi

echo
echo "== Summary (logs: ${WORK#"$ROOT"/})"
for d in "${DRILLS[@]}"; do printf "  %-16s %s\n" "$d" "${RESULT[$d]:-not run}"; done
echo
echo "In #cdebite-alerts: a red alert and a red summary per failure drill, a green summary for"
echo "the backfill, and 'stopping' then 'up and running' from the host for the terminate drill."
if [[ "$FAILED" == 0 ]]; then
  echo "ALL OK"
else
  echo "SOME DRILLS FAILED (see FAIL lines above)"
  exit 1
fi
