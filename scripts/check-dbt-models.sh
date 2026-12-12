#!/usr/bin/env bash
# CDEBite check: dbt builds silver and gold from bronze, tested, and incremental runs are safe.
#   - dbt has its own locked environment and packages, signs in to Snowflake as
#     TRANSFORMER with workload identity, and the project parses and lints clean
#   - dbt build (every model, data test and unit test) passes into my dev schemas
#   - gold has the row counts the sources say it should, every order finds its contract,
#     delivered orders have a margin, and no personal data reaches gold
#   - a second incremental run merges 0 rows and leaves every fact exactly as it was
#   - a full refresh of every fact gives exactly the same tables as the incremental build
#   - every gold model has an enforced contract, every gold column is documented, and
#     Snowflake has the comments, NOT NULL columns and primary keys the contracts declare
#   - Elementary records every run and test, and its HTML report builds
#   - a deliberately broken row fails its test, lands in TEST_FAILURES and in Elementary,
#     and is repaired by a rebuild
#   - prints courier cost by rate source, shift pay charged vs idle, and contract names
#     that differ from Supabase
#   - with --prod: the production build lands in CDEBITE_PROD with its primary keys, and
#     REPORTER can read gold but not silver
# Run from anywhere inside the repo:  bash scripts/check-dbt-models.sh [--prod]
# Needs: aws sso login as my admin role, uv, jq. Wakes the warehouse for about 6 minutes
# (8 with --prod). Builds into CDEBITE_DEV.DBT_<name>_* (transient, nothing to clean up).
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
PROD=0
[[ "${1:-}" == "--prod" ]] && PROD=1
export AWS_REGION="eu-central-1"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
ROOT=$(pwd)
LOGS="$ROOT/dbt/logs/checks"
mkdir -p "$LOGS"

# dbt runs from its own folder and environment; everything else runs from the repo root.
dbtx() { (cd "$ROOT/dbt" && uv run --no-sync dbt "$@"); }
RESULTS="$ROOT/dbt/target/run_results.json"
MANIFEST="$ROOT/dbt/target/manifest.json"
# dbt run results: "<status counts>" for one run_results.json
summary() { jq -r '[.results[].status] | group_by(.) | map("\(.[0])=\(length)") | join(" ")' "$1"; }

echo "== Tools and sign-ins"
caller=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
[[ -n "$caller" ]] && ok "AWS session" "${caller##*/}" || { fail "AWS session" "run: aws sso login"; exit 1; }
for t in jq uv; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done
eval "$(aws configure export-credentials --format env)"
SNOWFLAKE_ACCOUNT="$(sed -nE 's/^snowflake_organization_name *= *"(.*)"/\1/p' infra/snowflake/terraform.tfvars)-$(sed -nE 's/^snowflake_account_name *= *"(.*)"/\1/p' infra/snowflake/terraform.tfvars)"
export SNOWFLAKE_ACCOUNT SNOWFLAKE_USER=LAPTOP_ADMIN DBT_TARGET=dev
export DBT_DEV_NAME="${DBT_DEV_NAME:-TOSIN}"
ok "Snowflake account" "$SNOWFLAKE_ACCOUNT as $SNOWFLAKE_USER"

echo "== dbt project"
uv lock --check --project dbt >/dev/null 2>&1 && ok "dbt/uv.lock matches dbt/pyproject.toml" || fail "dbt/uv.lock matches dbt/pyproject.toml" "run: uv lock --project dbt"
uv sync --quiet --project dbt --group report >/dev/null 2>&1 && ok "uv sync --project dbt --group report (own .venv)" || { fail "uv sync --project dbt --group report (own .venv)"; exit 1; }
e=$(cd dbt && uv run --no-sync edr --version 2>/dev/null | awk '/Elementary version/ {print $3}')
[[ -n "$e" ]] && ok "Elementary CLI (edr)" "${e%.}" || fail "Elementary CLI (edr)" "missing from the report group"
v=$(dbtx --version 2>/dev/null | awk '/installed:/ {print $NF; exit}')
[[ "$v" == 1.12.* ]] && ok "dbt-core version" "$v" || fail "dbt-core version" "${v:-missing}"
if ! grep -q "dbt-core\|dbt-snowflake" "$ROOT/uv.lock"; then ok "dbt not in the Airflow-side lock (uv.lock)"; else fail "dbt not in the Airflow-side lock (uv.lock)" "dbt must stay in dbt/"; fi
dbtx deps >"$LOGS/deps.log" 2>&1 && ok "dbt deps" "$(grep -c 'Installed from' "$LOGS/deps.log") packages" || fail "dbt deps" "see $LOGS/deps.log"
[[ -f dbt/package-lock.yml ]] && ok "package-lock.yml pins package versions" || fail "package-lock.yml pins package versions" "commit dbt/package-lock.yml"
if dbtx debug >"$LOGS/debug.log" 2>&1; then
  ok "dbt debug (workload identity, role TRANSFORMER)" "$(grep -o 'Connection test: .*' "$LOGS/debug.log" | head -1)"
else
  fail "dbt debug (workload identity, role TRANSFORMER)" "see $LOGS/debug.log"; exit 1
fi
dbtx parse --no-partial-parse >"$LOGS/parse.log" 2>&1 && ok "dbt parse" || fail "dbt parse" "see $LOGS/parse.log"
n_models=$(jq '[.nodes[] | select(.resource_type=="model" and .package_name=="cde_bite")] | length' "$MANIFEST")
n_tests=$(jq '[.nodes[] | select(.resource_type=="test" and .package_name=="cde_bite")] | length' "$MANIFEST")
n_unit=$(jq '[.unit_tests[]?] | length' "$MANIFEST")
ok "project size" "$n_models models, $n_tests data tests, $n_unit unit tests"
grep -qi "deprecat" "$LOGS/parse.log" && fail "no deprecation warnings (v2-ready)" "see $LOGS/parse.log" || ok "no deprecation warnings (v2-ready)"
uv run --no-sync sqlfluff lint dbt/models dbt/tests >"$LOGS/sqlfluff.log" 2>&1 && ok "sqlfluff lint" || fail "sqlfluff lint" "see $LOGS/sqlfluff.log"

echo "== Build into my dev schemas (DBT_${DBT_DEV_NAME}_SILVER and _GOLD)"
dbtx build --full-refresh >"$LOGS/build.log" 2>&1
build_rc=$?
cp "$RESULTS" "$LOGS/build_results.json"
[[ $build_rc -eq 0 ]] && ok "dbt build --full-refresh" "$(summary "$LOGS/build_results.json")" \
  || fail "dbt build --full-refresh" "$(summary "$LOGS/build_results.json"); see $LOGS/build.log"
if [[ $build_rc -ne 0 ]]; then
  # Everything after this needs the built tables, so I stop here and show what broke.
  jq -r '.results[] | select(.status=="error" or .status=="fail") | "  \(.status | ascii_upcase)  \(.unique_id)\n        \((.message // "") | gsub("\n"; " ") | .[0:400])"' \
    "$LOGS/build_results.json"
  echo
  echo "SOME CHECKS FAILED (build failed, later sections need the built tables)"
  exit 1
fi
warns=$(jq -r '.results[] | select(.status=="warn") | .unique_id' "$LOGS/build_results.json")
[[ -z "$warns" ]] && ok "no test warnings" || info "tests that warn" "$(tr '\n' ' ' <<<"$warns")"
uv run --no-sync python scripts/check_dbt.py snapshot "$LOGS/after_build.json" || FAILED=1

echo "== Incremental rerun changes nothing"
dbtx run --select "path:models/gold/facts" >"$LOGS/rerun.log" 2>&1 \
  && ok "dbt run (facts, incremental)" "$(summary "$RESULTS")" || fail "dbt run (facts, incremental)" "see $LOGS/rerun.log"
merged=$(jq -r '[.results[] | .adapter_response.rows_affected // 0] | add' "$RESULTS")
[[ "$merged" == "0" ]] && ok "rows merged on a rerun" "0" || fail "rows merged on a rerun" "$merged (expected 0)"
uv run --no-sync python scripts/check_dbt.py compare "$LOGS/after_build.json" "after rerun" || FAILED=1

echo "== Full refresh gives the same facts as incremental"
dbtx run --select "path:models/gold/facts" --full-refresh >"$LOGS/full_refresh.log" 2>&1 \
  && ok "dbt run --full-refresh (facts)" "$(summary "$RESULTS")" || fail "dbt run --full-refresh (facts)" "see $LOGS/full_refresh.log"
uv run --no-sync python scripts/check_dbt.py compare "$LOGS/after_build.json" "after full refresh" || FAILED=1

echo "== Contracts and docs"
uv run --no-sync python scripts/check_dbt.py contracts "$MANIFEST" || FAILED=1
dbtx docs generate >"$LOGS/docs.log" 2>&1 \
  && ok "dbt docs generate" "$(jq '.nodes | length' "$ROOT/dbt/target/catalog.json") tables in the catalog; browse: cd dbt && uv run dbt docs serve" \
  || fail "dbt docs generate" "see $LOGS/docs.log"

echo "== Elementary"
uv run --no-sync python scripts/check_dbt.py elementary || FAILED=1

echo "== Drill: a broken row is caught, stored and repaired"
broken=$(uv run --no-sync python scripts/check_dbt.py drill-break 2>/dev/null | tail -1)
[[ -n "$broken" ]] && ok "broke one row in fct_orders (commission_rate 1.5)" "order $broken" || fail "broke one row in fct_orders" "update failed"
dbtx test --select fct_orders_commission_rate_is_a_rate >"$LOGS/drill.log" 2>&1
# run_results also holds Elementary's on-run-end hooks, so I pick the test by name
drill=$(jq -r '.results[] | select(.unique_id | contains("fct_orders_commission_rate_is_a_rate")) | "\(.status) \(.failures)"' "$RESULTS")
[[ "$drill" == "fail 1" ]] && ok "fct_orders_commission_rate_is_a_rate fails" "1 failing row" || fail "fct_orders_commission_rate_is_a_rate fails" "got: $drill (see $LOGS/drill.log)"
uv run --no-sync python scripts/check_dbt.py drill-verify "$broken" || FAILED=1
dbtx run --select fct_orders --full-refresh >"$LOGS/drill_repair.log" 2>&1 \
  && dbtx test --select fct_orders_commission_rate_is_a_rate >>"$LOGS/drill_repair.log" 2>&1 \
  && ok "rebuild repairs it and the test passes again" || fail "rebuild repairs it and the test passes again" "see $LOGS/drill_repair.log"

echo "== Elementary report"
rm -f "$LOGS/elementary_report.html"
(cd dbt && uv run --no-sync edr report --profiles-dir . --profile-target dev --project-dir . \
  --config-dir edr --file-path "$LOGS/elementary_report.html" --open-browser false \
  --project-name cde_bite) >"$LOGS/edr.log" 2>&1
if [[ -s "$LOGS/elementary_report.html" ]]; then
  ok "edr report" "open it: explorer.exe \"\$(wslpath -w $LOGS/elementary_report.html)\""
else
  fail "edr report" "see $LOGS/edr.log"
fi

echo "== Numbers to review"
uv run --no-sync python scripts/check_dbt.py review || FAILED=1

if [[ $PROD -eq 1 ]]; then
  echo "== Production build (CDEBITE_PROD.SILVER and GOLD)"
  DBT_TARGET=prod dbtx build >"$LOGS/prod.log" 2>&1 \
    && ok "dbt build --target prod" "$(summary "$RESULTS")" || fail "dbt build --target prod" "see $LOGS/prod.log"
  uv run --no-sync python scripts/check_dbt.py prod-keys || FAILED=1
  uv run --no-sync python scripts/check_dbt.py reporter || FAILED=1
else
  info "production build" "skipped (run with --prod)"
fi

echo "== Cost"
info "always on" "0 USD: dbt runs on CDEBITE_WH, billed per second only while it runs"
info "this check" "about 6 to 8 minutes of X-Small (about 0.1 to 0.15 credits)"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run --no-sync pre-commit run --all-files >/tmp/precommit-dbt-check.log 2>&1 \
  && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "see /tmp/precommit-dbt-check.log"

echo
if [[ $FAILED -eq 0 ]]; then echo "ALL OK"; else echo "SOME CHECKS FAILED"; exit 1; fi
