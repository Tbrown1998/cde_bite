#!/usr/bin/env bash
# CDEBite check: pull requests build their dbt changes in CDEBITE_CI, and only there.
#   - the cdebite-github-dbt AWS role exists, the AWS_DBT_ROLE_ARN secret is set and
#     dbt-pr-build is a required check
#   - Snowflake: CI_DBT signs in only through that role (no password, no key), and its role
#     CI_TRANSFORMER is refused every write outside CDEBITE_CI (tried for real) but can read
#     production gold, which --defer needs
#   - a real drill: a throwaway pull request that changes one gold model (a comment in
#     dim_date) gets a green dbt-pr-build that builds just that model and its tests into
#     CDEBITE_CI.PR_<number>_GOLD, while production's copy stays untouched; closing it
#     (never merged) runs dbt-pr-cleanup, which drops every PR_<number>* schema
#
# Run from anywhere inside the repo:  bash scripts/check-dbt-pr-builds.sh
# Needs: aws sso login, gh signed in, jq, uv. About 5 to 8 minutes, most of it waiting for
# GitHub Actions. The drill uses its own temporary clone, so my working copy isn't touched,
# and it deletes its branch at the end.
set -uo pipefail

ok()   { printf "  %-58s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-58s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-58s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
REPO="Tbrown1998/cde_bite"
RULESET_ID=28897012
DRILL_MODEL=dim_date
WAIT_MIN=20

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
ROOT=$(pwd)
set -a; [[ -f .env ]] && source .env; set +a

echo "== Tools and sign-ins"
acct=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
[[ -n "$acct" ]] && ok "AWS session" "${AWS_PROFILE:-default profile}" || { fail "AWS session" "run: aws sso login"; exit 1; }
gh auth status >/dev/null 2>&1 && ok "gh signed in" || { fail "gh signed in" "run: gh auth login"; exit 1; }
for t in jq uv git; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done
# The Snowflake connector signs a request with this AWS session (workload identity).
eval "$(aws configure export-credentials --format env)"
SF() { uv run --no-sync python scripts/check_dbt_pr_builds.py "$@"; }

echo "== AWS and GitHub"
aws iam get-role --role-name cdebite-github-dbt >/dev/null 2>&1 \
  && ok "AWS role cdebite-github-dbt" "trust and permissions: scripts/check-ci-oidc.sh" \
  || fail "AWS role cdebite-github-dbt" "missing: terraform apply in infra/ci"
secrets=$(gh api "repos/$REPO/actions/secrets" --jq '[.secrets[].name] | join(" ")' 2>/dev/null)
[[ " $secrets " == *" AWS_DBT_ROLE_ARN "* ]] && ok "Actions secret AWS_DBT_ROLE_ARN" \
  || fail "Actions secret AWS_DBT_ROLE_ARN" "missing: terraform apply in infra/github"
app=$(gh api "repos/$REPO/rulesets/$RULESET_ID" \
  --jq '.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context=="dbt-pr-build") | .integration_id' 2>/dev/null)
[[ "$app" == "15368" ]] && ok "dbt-pr-build is a required check" "from GitHub Actions only" \
  || fail "dbt-pr-build is a required check" "${app:-missing}: terraform apply in infra/github"

echo "== Snowflake"
SF access || FAILED=1

echo "== Drill: a throwaway pull request"
WORK=$(mktemp -d)
BRANCH="check/dbt_pr_drill_$(date -u +%Y%m%d%H%M%S)"
PR=""
cleanup() {
  [[ -n "$PR" ]] && gh api -X PATCH "repos/$REPO/pulls/$PR" -f state=closed >/dev/null 2>&1
  git -C "$ROOT" push --quiet origin --delete "$BRANCH" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

# Waits for one check run on a commit and prints its conclusion. Each event also leaves a
# "skipped" run of the other job (cleanup is skipped while the PR is open), so those don't count.
wait_check() {
  local sha=$1 name=$2 run="" i
  for ((i = 0; i < WAIT_MIN * 6; i++)); do
    run=$(gh api "repos/$REPO/commits/$sha/check-runs?check_name=$name" \
      --jq '[.check_runs[] | select(.conclusion != "skipped")] | sort_by(.started_at) | last
            | select(.status == "completed") | .conclusion' 2>/dev/null)
    [[ -n "$run" ]] && break
    sleep 10
  done
  echo "${run:-timed out}"
}

before=$(SF altered "$DRILL_MODEL" | jq -r .last_altered)
info "production GOLD.${DRILL_MODEL^^} last changed" "$before"
git clone --quiet --depth 1 "https://github.com/$REPO.git" "$WORK/repo" 2>/dev/null || { fail "temporary clone"; exit 1; }
(
  cd "$WORK/repo" || exit 1
  git switch --quiet -c "$BRANCH"
  echo "-- drill: a pull request that changes this model (never merged)" >> "dbt/models/gold/dimensions/$DRILL_MODEL.sql"
  git -c user.name="$(git -C "$ROOT" config user.name)" -c user.email="$(git -C "$ROOT" config user.email)" \
    commit --quiet --no-verify -am "Drill: touch $DRILL_MODEL to test pull request dbt builds"
  git remote set-url origin "$(git -C "$ROOT" remote get-url origin)"
  git push --quiet origin "$BRANCH"
) && ok "drill branch pushed" "$BRANCH" || { fail "drill branch pushed"; exit 1; }
sha=$(git -C "$WORK/repo" rev-parse HEAD)
PR=$(gh api -X POST "repos/$REPO/pulls" -f head="$BRANCH" -f base=main \
  -f title="Drill: pull request dbt build (closed without merging)" \
  -f body="Opened by scripts/check-dbt-pr-builds.sh to prove pull request dbt builds and cleanup. It closes itself." \
  --jq .number 2>/dev/null)
[[ -n "$PR" ]] && ok "drill pull request opened" "#$PR" || { fail "drill pull request opened"; exit 1; }

c=$(wait_check "$sha" dbt-pr-build)
[[ "$c" == "success" ]] && ok "dbt-pr-build passed" "https://github.com/$REPO/pull/$PR/checks" \
  || fail "dbt-pr-build passed" "$c: https://github.com/$REPO/pull/$PR/checks"
built=$(SF schemas "$PR")
tables=$(jq -r '.tables | join(" ")' <<<"$built")
[[ " $tables " == *" PR_${PR}_GOLD.${DRILL_MODEL^^} "* ]] && ok "built CDEBITE_CI.PR_${PR}_GOLD.${DRILL_MODEL^^}" \
  || fail "built CDEBITE_CI.PR_${PR}_GOLD.${DRILL_MODEL^^}" "found: ${tables:-nothing}"
n=$(jq '[.tables[] | select(startswith("PR_'"$PR"'_SILVER.") or startswith("PR_'"$PR"'_GOLD."))] | length' <<<"$built")
[[ "$n" == "1" ]] && ok "only the changed model was built" "unchanged models read from production" \
  || fail "only the changed model was built" "$n silver/gold tables"
info "schemas the build made" "$(jq -r '.schemas | join(" ")' <<<"$built")"
after=$(SF altered "$DRILL_MODEL" | jq -r .last_altered)
[[ "$after" == "$before" ]] && ok "production GOLD.${DRILL_MODEL^^} untouched" || fail "production GOLD.${DRILL_MODEL^^} untouched" "changed at $after"

gh api -X PATCH "repos/$REPO/pulls/$PR" -f state=closed >/dev/null 2>&1 && ok "drill pull request closed, not merged"
c=$(wait_check "$sha" dbt-pr-cleanup)
[[ "$c" == "success" ]] && ok "dbt-pr-cleanup passed" || fail "dbt-pr-cleanup passed" "$c"
left=$(SF schemas "$PR" | jq -r '.schemas | join(" ")')
[[ -z "$left" ]] && ok "every PR_${PR}* schema dropped" || fail "every PR_${PR}* schema dropped" "left: $left"
PR="" # closed already

echo
if [[ "$FAILED" == 0 ]]; then
  echo "ALL OK. Pull requests build their dbt changes in CDEBITE_CI and clean up after themselves."
  exit 0
fi
echo "Some checks FAILED. Fix them and run this again."
exit 1
