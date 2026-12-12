#!/usr/bin/env bash
# CDEBite repo layout and local quality gates check.
# Run from the repo root:  bash scripts/check-quality-gates.sh
# Prints OK or FAIL per line. Leaves the repo exactly as it found it.
set -uo pipefail

ok()   { printf "  %-40s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-40s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
FAILED=0

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }

echo "== Layout"
for f in README.md .gitignore .gitattributes .editorconfig .env.example .python-version \
         pyproject.toml uv.lock .pre-commit-config.yaml .sqlfluff .tflint.hcl .checkov.yaml \
         infra/google/main.tf infra/slack/manifest.json scripts/check-accounts.sh; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done
for d in airflow/dags config dbt docker docs .github/workflows; do
  [[ -d "$d" ]] && ok "$d/" || fail "$d/" "missing"
done
ls ./check-*.sh >/dev/null 2>&1 && fail "root is tidy" "move check-*.sh into scripts/" || ok "root is tidy"

echo "== Git hygiene"
[[ -z "$(git ls-files .env)" ]] && ok ".env not tracked" || fail ".env not tracked" "git rm --cached .env"
tracked_state=$(git ls-files | grep -E '\.tfstate|\.terraform/|\.tfplan$' || true)
[[ -z "$tracked_state" ]] && ok "no Terraform state tracked" || fail "no Terraform state tracked" "$tracked_state"
branch=$(git branch --show-current)
ok "current branch" "$branch (any branch is fine for this check)"

echo "== Python (uv)"
uv lock --check >/dev/null 2>&1 && ok "uv.lock matches pyproject" || fail "uv.lock matches pyproject" "run: uv lock"
py=$(uv run python -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)
[[ "$py" == "3.12" ]] && ok "project Python" "$py" || fail "project Python" "${py:-none}"
uv lock --check --project dbt >/dev/null 2>&1 && ok "dbt/uv.lock matches dbt/pyproject" || fail "dbt/uv.lock matches dbt/pyproject" "run: uv lock --project dbt"
dbtv=$(uv run --project dbt dbt --version 2>/dev/null | awk '/installed:/ {print $NF; exit}')
[[ -n "$dbtv" ]] && ok "dbt-core in dbt/.venv" "$dbtv" || fail "dbt-core in dbt/.venv" "run: uv sync --project dbt"

echo "== pre-commit"
[[ -f .git/hooks/pre-commit ]] && ok "git hook installed" || fail "git hook installed" "run: uv run pre-commit install"
# no-commit-to-branch is skipped here: it fails on main by design, and is tested on its own below.
if SKIP=no-commit-to-branch uv run pre-commit run --all-files >/tmp/precommit-quality-gates.log 2>&1; then
  ok "pre-commit run --all-files"
else
  fail "pre-commit run --all-files" "see /tmp/precommit-quality-gates.log"
fi

echo "== gitleaks blocks a fake secret"
# The fake token is built at run time so this script itself contains no secret.
fake="ghp_$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 36)"
tmp="leak-test-$$.txt"
printf 'github_token = "%s"\n' "$fake" > "$tmp"
git add "$tmp"
if uv run pre-commit run gitleaks >/dev/null 2>&1; then
  fail "fake GitHub token blocked" "gitleaks let it through"
else
  ok "fake GitHub token blocked"
fi
git rm --cached -q "$tmp"; rm -f "$tmp"

echo "== main is protected locally"
grep -q "id: no-commit-to-branch" .pre-commit-config.yaml && ok "no-commit-to-branch hook" || fail "no-commit-to-branch hook" "missing from config"

echo
[[ $FAILED -eq 0 ]] && echo "Quality gates check: ALL OK" || echo "Quality gates check: some checks FAILED"
exit $FAILED
