#!/usr/bin/env bash
# CDEBite check: my dlt extract pipelines land every source in S3, incrementally and append-only.
#   - the registry passes its rules, the pytest suite passes, the extract libraries fit
#     Airflow's constraints, and uv.lock is current
#   - the sheet ID map is in SSM on my data key, and the Airflow host role can read it
#     but still can't delete anything in landing (IAM policy simulator)
#   - each pipeline runs three times against the real sources:
#       run 1 and run 2 share one dlt folder: run 2 brings no incremental rows
#       run 3 uses a brand new dlt folder (a new host): still no incremental rows
#   - landing holds every table under source/table/YYYY/MM/DD/ with _dlt_load_id and _dlt_id,
#     with every Supabase key, every bootcamp file and a full copy of every sheet
#   - no object in my landing prefixes was ever overwritten or deleted (S3 versions)
# Run from anywhere inside the repo:  bash scripts/check-extract-pipelines.sh
# Needs: aws sso login as my admin role, jq, uv, LANDING_BUCKET_URL in .env, the profiling
# snapshot (analysis/profiling/snapshot.json) for expected row counts.
# Writes to landing (adds files, never removes). Each run adds one more full copy of
# couriers and the 4 sheets, a few hundred KB.
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
export AWS_REGION="eu-central-1"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
SNAP=analysis/profiling/snapshot.json
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "== Tools and sign-ins"
caller=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
[[ -n "$caller" ]] && ok "AWS session" "${caller##*/}" || { fail "AWS session" "run: aws sso login"; exit 1; }
for t in jq uv; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done
LANDING_BUCKET_URL=${LANDING_BUCKET_URL:-$(grep -E '^LANDING_BUCKET_URL=' .env 2>/dev/null | cut -d= -f2- | tr -d '"')}
[[ "$LANDING_BUCKET_URL" == s3://cdebite-landing-* ]] && ok "LANDING_BUCKET_URL" "$LANDING_BUCKET_URL" \
  || { fail "LANDING_BUCKET_URL" "add LANDING_BUCKET_URL=s3://cdebite-landing-... to .env"; exit 1; }
export LANDING_BUCKET_URL
BUCKET=${LANDING_BUCKET_URL#s3://}; BUCKET=${BUCKET%%/*}
[[ -f "$SNAP" ]] && ok "$SNAP" || { fail "$SNAP" "missing: expected counts come from it"; exit 1; }

echo "== Code"
uv lock --check >/dev/null 2>&1 && ok "uv.lock matches pyproject.toml" || fail "uv.lock matches pyproject.toml" "run: uv lock"
uv sync --quiet >/dev/null 2>&1 && ok "uv sync (dev + extract groups)" || fail "uv sync (dev + extract groups)"
out=$(uv run --no-sync python -m extract.registry 2>&1) && ok "registry rules" "${out#OK   }" || fail "registry rules" "$out"
# Judge pytest by its exit code. addopts="" drops the -q from pyproject.toml, so the last
# line is the summary ("23 passed in 5.0s") instead of a row of dots.
if uv run --no-sync pytest -o addopts="" -q >"$WORK/pytest.log" 2>&1; then
  ok "pytest (fake sources)" "$(tail -1 "$WORK/pytest.log")"
else
  fail "pytest (fake sources)" "$(tail -3 "$WORK/pytest.log" | tr '\n' ' ')"
fi
# The pipeline's own environment in the image is built from uv.lock, so it must match.
out=$(uv lock --check 2>&1)
[[ $? == 0 ]] && ok "uv.lock up to date (pipeline environment)" || fail "uv.lock up to date (pipeline environment)" "$(tail -2 <<<"$out")"
grep -q "id: source-registry" .pre-commit-config.yaml && ok "registry hook in pre-commit" || fail "registry hook in pre-commit"
grep -q "uv run --no-sync pytest" .github/workflows/quality.yml && ok "pytest in CI" || fail "pytest in CI"

echo "== Secrets the pipelines read (values never printed)"
for p in supabase/credentials bootcamp/aws_access_key_id bootcamp/aws_secret_access_key google/sheets_sa_key google/sheet_ids; do
  len=$(aws ssm get-parameter --name "/cdebite/shared/$p" --with-decryption --query 'length(Parameter.Value)' --output text 2>/dev/null)
  [[ "${len:-0}" =~ ^[0-9]+$ && "${len:-0}" -gt 0 ]] && ok "/cdebite/shared/$p" "readable" || fail "/cdebite/shared/$p" "not readable"
done
key=$(aws ssm describe-parameters --parameter-filters "Key=Name,Values=/cdebite/shared/google/sheet_ids" --query 'Parameters[0].KeyId' --output text 2>/dev/null)
[[ "$key" == "alias/cdebite-data" || "$key" == *a4743cbb-aca8-4bb0-abaa-13c211c5c60a* ]] && ok "sheet_ids on my data key" "$key" \
  || fail "sheet_ids on my data key" "${key:-missing}: run scripts/store-sheet-ids.py"
tables=$(aws ssm get-parameter --name /cdebite/shared/google/sheet_ids --with-decryption --query Parameter.Value --output text 2>/dev/null | jq -r 'keys | join(",")' 2>/dev/null)
want=$(uv run --no-sync python -c "from extract.registry import load_registry as l; print(','.join(sorted(t.name for t in l().source('sheets').tables)))" 2>/dev/null)
[[ -n "$tables" && "$tables" == "$want" ]] && ok "sheet_ids covers every sheet table" "4 tables" || fail "sheet_ids covers every sheet table" "have: ${tables:-none}"

echo "== Airflow host role (IAM policy simulator)"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
ROLE="arn:aws:iam::${ACCOUNT}:role/cdebite/cdebite-airflow-host"
# The role's permissions boundary only allows requests in my region from my own roles, so
# the simulator needs those two request facts, or it reports an explicit deny for everything.
sim() {  # action resource -> allowed | implicitDeny | explicitDeny
  aws iam simulate-principal-policy --policy-source-arn "$ROLE" --action-names "$1" \
    --resource-arns "$2" \
    --context-entries "ContextKeyName=aws:RequestedRegion,ContextKeyValues=${AWS_REGION},ContextKeyType=string" \
                      "ContextKeyName=aws:PrincipalArn,ContextKeyValues=${ROLE},ContextKeyType=string" \
    --query 'EvaluationResults[0].EvalDecision' --output text 2>/dev/null
}
d=$(sim ssm:GetParameter "arn:aws:ssm:eu-central-1:${ACCOUNT}:parameter/cdebite/shared/google/sheet_ids")
[[ "$d" == "allowed" ]] && ok "host may read google/sheet_ids" || fail "host may read google/sheet_ids" "$d: is infra/iam applied?"
d=$(sim ssm:GetParameter "arn:aws:ssm:eu-central-1:${ACCOUNT}:parameter/cdebite/shared/some/other")
[[ "$d" != "allowed" ]] && ok "host refused other parameters" "$d" || fail "host refused other parameters" "$d"
d=$(sim s3:PutObject "arn:aws:s3:::${BUCKET}/supabase/orders/x.parquet")
[[ "$d" == "allowed" ]] && ok "host may add files to landing" || fail "host may add files to landing" "$d"
d=$(sim s3:DeleteObject "arn:aws:s3:::${BUCKET}/supabase/_dlt_pipeline_state/x.jsonl")
[[ "$d" != "allowed" ]] && ok "host refused deletes in landing" "$d" || fail "host refused deletes in landing" "$d"

echo "== Three runs per source (this takes a few minutes)"
INCREMENTAL=$(uv run --no-sync python -c "
from extract.registry import load_registry as l
print(' '.join(f'{s.name}.{t.name}' for s in l().sources for t in s.tables if t.load != 'full_refresh_append'))")
FULL=$(uv run --no-sync python -c "
from extract.registry import load_registry as l
print(' '.join(f'{s.name}.{t.name}' for s in l().sources for t in s.tables if t.load == 'full_refresh_append'))")
expected() {  # source.table -> snapshot rows (s3 is stored as s3.<stream>)
  local k=$1; [[ "$k" == bootcamp_s3.* ]] && k="s3.${k#bootcamp_s3.}"
  jq -r --arg k "$k" '.entities[$k].rows // empty' "$SNAP"
}
rows_of() {  # json source.table -> rows in that run
  local t=${2#*.}; jq -r --arg t "$t" '.rows[$t] // 0' <<<"$1"
}
for src in supabase bootcamp_s3 sheets; do
  for run in 1 2 3; do
    dir="$WORK/host-a"; [[ "$run" == 3 ]] && dir="$WORK/host-b"
    if uv run --no-sync python -m extract run "$src" --json --pipelines-dir "$dir" \
         >"$WORK/$src-$run.out" 2>"$WORK/$src-$run.err"; then
      ok "$src run $run" "$(tail -1 "$WORK/$src-$run.out" | jq -r '[.rows | to_entries[] | "\(.key)=\(.value)"] | join(" ")')"
    else
      fail "$src run $run" "see $WORK/$src-$run.err (copied to /tmp/extract-$src-$run.err)"
      cp "$WORK/$src-$run.err" "/tmp/extract-$src-$run.err"
    fi
  done
  for run in 2 3; do
    res=$(tail -1 "$WORK/$src-$run.out" 2>/dev/null)
    [[ -z "$res" ]] && continue
    what="same dlt folder"; [[ "$run" == 3 ]] && what="new dlt folder"
    for t in $INCREMENTAL; do
      [[ "$t" == "$src".* ]] || continue
      n=$(rows_of "$res" "$t")
      [[ "$n" == "0" ]] && ok "run $run ($what): $t nothing new" || fail "run $run ($what): $t nothing new" "$n rows loaded again"
    done
    for t in $FULL; do
      [[ "$t" == "$src".* ]] || continue
      n=$(rows_of "$res" "$t"); e=$(expected "$t")
      [[ "$n" == "$e" ]] && ok "run $run ($what): $t full copy" "$n rows" || fail "run $run ($what): $t full copy" "$n rows, expected $e"
    done
  done
done

echo "== What landed"
uv run --no-sync python scripts/check_landing.py tables >"$WORK/tables.json" 2>"$WORK/tables.err" \
  || fail "read landing" "$(tail -3 "$WORK/tables.err")"
for t in $INCREMENTAL $FULL; do
  j=$(jq -c --arg t "$t" '.[$t]' "$WORK/tables.json" 2>/dev/null)
  [[ -z "$j" || "$j" == null ]] && { fail "$t" "not found in landing"; continue; }
  files=$(jq -r .files <<<"$j"); dated=$(jq -r .dated_paths <<<"$j"); missing=$(jq -r '.missing_load_columns | join(",")' <<<"$j")
  [[ "$files" -gt 0 && "$dated" == true && -z "$missing" ]] && ok "$t files, YYYY/MM/DD paths, _dlt columns" "$files files" \
    || fail "$t files, YYYY/MM/DD paths, _dlt columns" "files=$files dated=$dated missing=$missing"
  e=$(expected "$t")
  case "$t" in
    bootcamp_s3.*)
      want_files=$(jq -r --arg k "s3.${t#bootcamp_s3.}" '.entities[$k].files' "$SNAP")
      sf=$(jq -r .source_files <<<"$j"); r=$(jq -r .rows <<<"$j")
      [[ "$sf" == "$want_files" && "$r" == "$e" ]] && ok "$t every bootcamp file once" "$sf files, $r rows" \
        || fail "$t every bootcamp file once" "$sf files / $r rows, expected $want_files / $e" ;;
    *)
      if [[ " $FULL " == *" $t "* ]]; then
        n=$(jq -r .latest_load_rows <<<"$j")
        [[ "$n" == "$e" ]] && ok "$t latest copy complete" "$n rows" || fail "$t latest copy complete" "$n rows, expected $e"
      else
        k=$(jq -r .distinct_keys <<<"$j")
        [[ "$k" == "$e" ]] && ok "$t every key present" "$k keys" || fail "$t every key present" "$k keys, expected $e"
      fi ;;
  esac
done

echo "== Append-only (S3 versions under my source prefixes)"
uv run --no-sync python scripts/check_landing.py history >"$WORK/history.json" 2>/dev/null || fail "read versions"
over=$(jq -r .overwritten_count "$WORK/history.json"); dm=$(jq -r .delete_marker_count "$WORK/history.json")
objs=$(jq -r .objects "$WORK/history.json")
[[ "$over" == "0" ]] && ok "nothing overwritten" "$objs objects, 1 version each" || fail "nothing overwritten" "$over keys: $(jq -c '.overwritten[:3]' "$WORK/history.json")"
[[ "$dm" == "0" ]] && ok "nothing deleted" "0 delete markers" || fail "nothing deleted" "$dm delete markers"
state=$(aws s3 ls "s3://$BUCKET/supabase/_dlt_pipeline_state/" 2>/dev/null | wc -l)
# dlt writes a state file only when a cursor moved, so runs with nothing new add none.
[[ "$state" -ge 1 ]] && ok "dlt state kept in landing" "$state state files for supabase" || fail "dlt state kept in landing" "$state files"

echo "== Cost"
info "always on" "0 USD added; S3 storage for landing is a few cents a month at this size"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run --no-sync pre-commit run --all-files >/tmp/precommit-extract-check.log 2>&1 \
  && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "see /tmp/precommit-extract-check.log"

echo
if [[ "$FAILED" != "0" ]]; then echo "SOME CHECKS FAILED (see FAIL lines)"; exit 1; fi
echo "ALL OK"
