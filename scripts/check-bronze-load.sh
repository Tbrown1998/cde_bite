#!/usr/bin/env bash
# CDEBite check: my landing files load into Snowflake bronze, once each, with a quarantine.
#   - the loader's tests pass, its libraries fit Airflow's constraints, uv.lock is current
#   - the Parquet file format is applied and only LOADER may use it
#   - every registry table loads into CDEBITE_RAW.BRONZE as LOADER, and a second run
#     loads 0 files (Snowflake's COPY load history)
#   - each bronze table is owned by LOADER, has schema evolution on and the load columns,
#     and holds every landing file with exactly the file's row count, no row twice
#   - a corrupt file is skipped while the good file next to it loads, and the corrupt
#     one is recorded in AUDIT.FILE_LOADS as LOAD_FAILED
#   - a file with new columns adds them to bronze with no code change
#   - Terraform for the snowflake stack shows no drift
# Run from anywhere inside the repo:  bash scripts/check-bronze-load.sh
# Needs: aws sso login as my admin role, jq, uv, LANDING_BUCKET_URL in .env.
# Writes a few KB of scratch files to landing under _checks/bronze/ (kept, landing never
# deletes) and drops the scratch bronze tables it makes. Wakes the warehouse for 1 to 2 minutes.
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
export AWS_REGION="eu-central-1"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "== Tools and sign-ins"
caller=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
[[ -n "$caller" ]] && ok "AWS session" "${caller##*/}" || { fail "AWS session" "run: aws sso login"; exit 1; }
for t in jq uv terraform; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done
LANDING_BUCKET_URL=${LANDING_BUCKET_URL:-$(grep -E '^LANDING_BUCKET_URL=' .env 2>/dev/null | cut -d= -f2- | tr -d '"')}
[[ "$LANDING_BUCKET_URL" == s3://cdebite-landing-* ]] && ok "LANDING_BUCKET_URL" "$LANDING_BUCKET_URL" \
  || { fail "LANDING_BUCKET_URL" "add LANDING_BUCKET_URL=s3://cdebite-landing-... to .env"; exit 1; }
export LANDING_BUCKET_URL
BUCKET=${LANDING_BUCKET_URL#s3://}; BUCKET=${BUCKET%%/*}
n=$(aws s3 ls "s3://$BUCKET/supabase/users/" --recursive 2>/dev/null | grep -c '\.parquet$')
[[ "$n" -gt 0 ]] && ok "landing has files to load" "$n supabase/users files" \
  || { fail "landing has files to load" "run the extract pipelines first"; exit 1; }

echo "== Code"
uv lock --check >/dev/null 2>&1 && ok "uv.lock matches pyproject.toml" || fail "uv.lock matches pyproject.toml" "run: uv lock"
uv sync --quiet >/dev/null 2>&1 && ok "uv sync (dev + extract + load groups)" || fail "uv sync (dev + extract + load groups)"
if uv run --no-sync pytest -o addopts="" -q tests/load >"$WORK/pytest.log" 2>&1; then
  ok "pytest tests/load (fake Snowflake)" "$(tail -1 "$WORK/pytest.log")"
else
  fail "pytest tests/load (fake Snowflake)" "$(tail -3 "$WORK/pytest.log" | tr '\n' ' ')"
fi
# The pipeline's own environment in the image is built from uv.lock, so it must match.
out=$(uv lock --check 2>&1)
[[ $? == 0 ]] && ok "uv.lock up to date (pipeline environment)" || fail "uv.lock up to date (pipeline environment)" "$(tail -2 <<<"$out")"
listed=$(uv run --no-sync python -m load list 2>/dev/null | grep -c 'CDEBITE_RAW.BRONZE')
[[ "$listed" == "12" ]] && ok "loader maps every registry table" "12 bronze tables" || fail "loader maps every registry table" "$listed"
[[ -f infra/snowflake/file_format.tf ]] && ok "infra/snowflake/file_format.tf" || fail "infra/snowflake/file_format.tf" "missing"

# The Snowflake driver signs in with my AWS session as LAPTOP_ADMIN.
eval "$(aws configure export-credentials --format env)"
SNOWFLAKE_ACCOUNT="$(sed -nE 's/^snowflake_organization_name *= *"(.*)"/\1/p' infra/snowflake/terraform.tfvars)-$(sed -nE 's/^snowflake_account_name *= *"(.*)"/\1/p' infra/snowflake/terraform.tfvars)"
export SNOWFLAKE_ACCOUNT SNOWFLAKE_USER=LAPTOP_ADMIN
uv run --no-sync python scripts/check_bronze.py || FAILED=1

echo "== Terraform matches Snowflake (no drift)"
terraform -chdir=infra/snowflake init -backend-config=../backend.hcl -input=false >/dev/null 2>&1 || fail "infra/snowflake init"
terraform -chdir=infra/snowflake plan -lock=false -detailed-exitcode -input=false >/tmp/bronze-check-plan.log 2>&1
case $? in
  0) ok "infra/snowflake: no changes" ;;
  2) fail "infra/snowflake: no changes" "plan shows changes: see /tmp/bronze-check-plan.log" ;;
  *) fail "infra/snowflake: no changes" "plan failed: see /tmp/bronze-check-plan.log" ;;
esac

echo "== Cost"
info "always on" "0 USD: COPY runs on CDEBITE_WH, billed per second only while it runs"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run --no-sync pre-commit run --all-files >/tmp/precommit-bronze-check.log 2>&1 \
  && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "see /tmp/precommit-bronze-check.log"

echo
if [[ "$FAILED" != "0" ]]; then echo "SOME CHECKS FAILED (see FAIL lines)"; exit 1; fi
echo "ALL OK"
