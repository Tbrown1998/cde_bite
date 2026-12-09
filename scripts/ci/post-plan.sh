#!/usr/bin/env bash
# Posts a Terraform plan to the run summary and, on pull requests, as a PR comment.
# One comment per stack, updated in place on every push. The AWS account ID is
# replaced with *** first: this repo is public and so are its PR comments.
#
# Usage: post-plan.sh <plan.txt>
# Env:   STACK, EXITCODE (0 no changes, 1 error, 2 changes), GH_TOKEN,
#        PR_NUMBER (empty outside pull requests), GITHUB_* from Actions.
set -euo pipefail

plan_file="${1:?usage: post-plan.sh <plan.txt>}"
: "${STACK:?}" "${EXITCODE:?}"
marker="<!-- terraform-plan:${STACK} -->"
max_chars=60000 # GitHub comments are limited to 65,536 characters

account_id=$(aws sts get-caller-identity --query Account --output text 2>/dev/null || true)

redact() {
  if [ -n "$account_id" ]; then
    sed "s/${account_id}/***/g"
  else
    cat
  fi
}

case "$EXITCODE" in
  0) status="No changes." ;;
  2) status="$(grep -E '^Plan: ' "$plan_file" | tail -n 1 || echo 'Changes planned.')" ;;
  *) status="Plan failed. See the run log." ;;
esac

# Drop Terraform's "Saved the plan to ..." footer, then move +, - and ~ to the start
# of each line so GitHub's diff highlighting colours them.
plan_body=$(redact < "$plan_file" \
  | awk '/^Saved the plan to:/ { exit }
         { line[NR] = $0; if ($0 !~ /^[[:space:]]*$/ && index($0, "─") != 1) last = NR }
         END { for (i = 1; i <= last; i++) print line[i] }' \
  | sed -E 's/^( +)([-+~])/\2\1/')
if [ "${#plan_body}" -gt "$max_chars" ]; then
  plan_body="${plan_body:0:$max_chars}
... (cut to fit a comment; the full plan is in the run log)"
fi

run_url="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
comment_file=$(mktemp)
cat > "$comment_file" <<BODY
${marker}
### Terraform plan: \`infra/${STACK}\`

**${status}**

<details><summary>Show plan</summary>

\`\`\`diff
${plan_body}
\`\`\`

</details>

Commit ${GITHUB_SHA:0:7}, [run log](${run_url})
BODY

cat "$comment_file" >> "$GITHUB_STEP_SUMMARY"

if [ -z "${PR_NUMBER:-}" ]; then
  exit 0
fi

existing=$(gh api "repos/${GITHUB_REPOSITORY}/issues/${PR_NUMBER}/comments?per_page=100" \
  --jq ".[] | select(.body | startswith(\"${marker}\")) | .id" | head -n 1)

if [ -n "$existing" ]; then
  gh api -X PATCH "repos/${GITHUB_REPOSITORY}/issues/comments/${existing}" -F "body=@${comment_file}" > /dev/null
  echo "Updated plan comment ${existing} on PR #${PR_NUMBER}."
else
  gh api -X POST "repos/${GITHUB_REPOSITORY}/issues/${PR_NUMBER}/comments" -F "body=@${comment_file}" > /dev/null
  echo "Posted plan comment on PR #${PR_NUMBER}."
fi
