#!/usr/bin/env bash
# CDEBite check: my source profiling is complete, safe to publish, and still matches the sources.
#   - the profiling helper, the 3 notebooks, the row count snapshot and the findings doc exist
#   - profiling libraries sit in their own uv group, so the Airflow image never ships them
#   - notebooks are committed without outputs, and nothing in analysis/ or the findings doc
#     looks like an email address or a phone number
#   - the 4 secrets profiling needs are readable from SSM (values never printed)
#   - live row counts of all source entities compared with the snapshot (are sources changing?)
#   - the findings doc covers every entity and the Spark, grain and incremental decisions
# Run from anywhere inside the repo:  bash scripts/check-source-profile.sh
# Needs: aws sso login as my admin role, jq, uv, GOOGLE_SHEET_IDS in .env.
# Read-only: it reads Supabase, the bootcamp bucket and the sheets, and changes nothing.
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
export AWS_REGION="eu-central-1"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
P=analysis/profiling
DOC=docs/source-profile.md

echo "== Tools and sign-ins"
caller=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
[[ -n "$caller" ]] && ok "AWS session" "${caller##*/}" || { fail "AWS session" "run: aws sso login"; exit 1; }
for t in jq uv; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done

echo "== Files"
for f in "$P/sources.py" "$P/counts.py" "$P/README.md" \
         "$P/01_supabase.ipynb" "$P/02_s3_events.ipynb" "$P/03_sheets.ipynb"; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done
[[ -f "$P/snapshot.json" ]] && ok "$P/snapshot.json" \
  || fail "$P/snapshot.json" "run: uv run --group profiling python $P/counts.py --write"
FINDINGS_EXPECTED=0
[[ -f "$DOC" ]] && FINDINGS_EXPECTED=1
[[ "$FINDINGS_EXPECTED" == "1" ]] && ok "$DOC" || info "$DOC" "comes after I run the notebooks"

echo "== Dependencies"
grep -Eq '^profiling = \[' pyproject.toml && ok "uv group 'profiling' in pyproject.toml" || fail "uv group 'profiling' in pyproject.toml"
main_deps=$(sed -n '/^dependencies = \[/,/^\]/p' pyproject.toml)
if grep -Eq 'duckdb|gspread|ipykernel' <<<"$main_deps"; then
  fail "profiling libraries kept out of main dependencies" "move them to the profiling group"
else
  ok "profiling libraries kept out of main dependencies"
fi
uv lock --check >/dev/null 2>&1 && ok "uv.lock matches pyproject.toml" || fail "uv.lock matches pyproject.toml" "run: uv lock"
uv run --quiet --group profiling python -c "import boto3, duckdb, gspread, pandas" >/dev/null 2>&1 \
  && ok "profiling group imports" "$(uv run --quiet --group profiling python -c 'import duckdb; print("duckdb", duckdb.__version__)' 2>/dev/null)" \
  || fail "profiling group imports" "run: uv sync --group profiling"

echo "== Safe to publish"
grep -q "id: nbstripout" .pre-commit-config.yaml && ok "nbstripout hook in pre-commit" || fail "nbstripout hook in pre-commit"
for nb in "$P"/*.ipynb; do
  n=$(jq '[.cells[] | select(.cell_type == "code") | select((.outputs | length) > 0 or .execution_count != null)] | length' "$nb" 2>/dev/null)
  [[ "$n" == "0" ]] && ok "no outputs in $(basename "$nb")" || fail "no outputs in $(basename "$nb")" "${n:-unreadable} cells with output: run nbstripout"
done
scan=("$P")
[[ -f "$DOC" ]] && scan+=("$DOC")
emails=$(grep -rEoh '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' "${scan[@]}" 2>/dev/null | grep -v '@example\.' | wc -l)
[[ "$emails" == "0" ]] && ok "no email addresses in profiling files" || fail "no email addresses in profiling files" "$emails found"
phones=$(grep -rEoh '\+?351[ -]?[0-9]{3}[ -]?[0-9]{3}[ -]?[0-9]{3}|\b9[1-6][0-9]{7}\b' "${scan[@]}" 2>/dev/null | wc -l)
[[ "$phones" == "0" ]] && ok "no Portuguese phone numbers in profiling files" || fail "no Portuguese phone numbers in profiling files" "$phones found"

echo "== Secrets profiling reads (values never printed)"
for p in supabase/credentials bootcamp/aws_access_key_id bootcamp/aws_secret_access_key google/sheets_sa_key; do
  len=$(aws ssm get-parameter --name "/cdebite/shared/$p" --with-decryption --query 'length(Parameter.Value)' --output text 2>/dev/null)
  [[ "${len:-0}" =~ ^[0-9]+$ && "${len:-0}" -gt 0 ]] && ok "/cdebite/shared/$p" "readable" || fail "/cdebite/shared/$p" "not readable"
done

echo "== Live row counts vs snapshot"
if [[ -f "$P/snapshot.json" ]]; then
  out=$(cd "$P" && uv run --quiet --group profiling python counts.py --compare 2>&1)
  rc=$?
  while IFS= read -r line; do
    status=${line%% *}
    rest=$(sed -E 's/^[A-Z]+ +//' <<<"$line")
    case "$status" in
      SAME)    ok "$(awk '{print $1}' <<<"$rest")" "same rows: $(awk '{print $4}' <<<"$rest")" ;;
      GREW)    info "$(awk '{print $1}' <<<"$rest")" "grew: $(awk '{print $2" -> "$4}' <<<"$rest") (source is live)" ;;
      SHRANK)  info "$(awk '{print $1}' <<<"$rest")" "shrank: $(awk '{print $2" -> "$4}' <<<"$rest") (hard deletes)" ;;
      MISSING) fail "$(awk '{print $1}' <<<"$rest")" "in only one of snapshot or source" ;;
      snapshot) info "snapshot" "${line#snapshot taken }" ;;
      *)       [[ -n "$line" ]] && echo "    $line" ;;
    esac
  done <<<"$out"
  [[ "$rc" == "0" ]] && ok "every entity counted" || fail "every entity counted" "see lines above"
  entities=$(jq -r '.entities | keys[]' "$P/snapshot.json" 2>/dev/null)
  n=$(wc -l <<<"$entities")
  [[ "$n" -ge 12 ]] && ok "snapshot has 12 or more entities" "$n" || fail "snapshot has 12 or more entities" "$n"
else
  info "live row counts" "skipped until snapshot.json exists"
fi

echo "== Findings doc"
if [[ "$FINDINGS_EXPECTED" == "1" ]]; then
  for e in ${entities:-}; do
    name=${e#*.}
    grep -qi "$name" "$DOC" && ok "covers $name" || fail "covers $name" "not mentioned in $DOC"
  done
  for topic in "Spark" "grain" "SCD2" "incremental"; do
    grep -qi "$topic" "$DOC" && ok "decision written: $topic" || fail "decision written: $topic"
  done
  grep -qiE 'TODO|TBD' "$DOC" && fail "no TODO or TBD left in $DOC" || ok "no TODO or TBD left in $DOC"
else
  info "findings doc" "skipped until $DOC exists"
fi

echo "== Cost"
info "always on" "0 USD: profiling runs on my laptop, no AWS resources, no Snowflake"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run pre-commit run --all-files >/tmp/precommit-profile-check.log 2>&1 \
  && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "see /tmp/precommit-profile-check.log"

echo
if [[ "$FAILED" != "0" ]]; then echo "SOME CHECKS FAILED (see FAIL lines)"; exit 1; fi
if [[ "$FINDINGS_EXPECTED" == "0" ]]; then echo "PROFILING OK (findings doc comes next)"; exit 0; fi
echo "ALL OK"
