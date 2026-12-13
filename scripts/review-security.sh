#!/usr/bin/env bash
# CDEBite review: who can do what in my AWS account, what it costs, and which security
# checks I chose to skip. Read only; about a minute.
#
#   - the root user has MFA and no access keys
#   - IAM users (long-lived identities from before this project): their access keys, when
#     each was last used, console passwords and MFA. I sign in through IAM Identity Center
#     and every workload uses a role, so any active key here is a leftover to remove
#   - every policy on my cdebite-* roles passes IAM Access Analyzer's policy validation
#     with no errors (security warnings are listed for me to judge), trust policies included
#   - IAM Access Analyzer has no active finding: nothing is shared outside my account
#   - every Checkov check I skip, with the reason written next to it
#   - my budget: the limit, this month's spend and forecast, and that the alert email is
#     confirmed; this month's cost by service
#
# Run from anywhere inside the repo:  bash scripts/review-security.sh
# Needs: aws sso login as my admin role, jq. Cost Explorer charges 0.01 USD per request
# (this makes two).
set -uo pipefail

ok()   { printf "  %-66s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-66s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
warn() { printf "  %-66s WARN  %s\n" "$1" "${2:-}"; }
info() { printf "  %-66s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
REGION=eu-central-1
KEY_MAX_AGE_DAYS=90

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
if [[ -z "${AWS_PROFILE:-}" && -f .env ]]; then
  p=$(sed -n 's/^AWS_PROFILE=//p' .env | tail -1 | tr -d '"'); [[ -n "$p" ]] && export AWS_PROFILE="$p"
fi
export AWS_REGION=$REGION AWS_DEFAULT_REGION=$REGION
command -v jq >/dev/null || { echo "jq is missing: sudo apt install -y jq"; exit 1; }
ACCOUNT=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) || { echo "No AWS session: aws sso login"; exit 1; }
now=$(date -u +%s)
age_days() { echo $(( (now - $(date -u -d "$1" +%s)) / 86400 )); }

echo "CDEBite security and cost review (account $ACCOUNT)"
echo "== Root user"
summary=$(aws iam get-account-summary --query SummaryMap --output json)
[[ "$(jq -r .AccountMFAEnabled <<<"$summary")" == 1 ]] && ok "root has MFA" || fail "root has MFA"
[[ "$(jq -r .AccountAccessKeysPresent <<<"$summary")" == 0 ]] && ok "root has no access keys" || fail "root has no access keys"

echo "== IAM users (I sign in with Identity Center; workloads use roles)"
users=$(aws iam list-users --query 'Users[].UserName' --output text)
if [[ -z "$users" ]]; then
  ok "no IAM users at all"
fi
for u in $users; do
  pw=$(aws iam get-login-profile --user-name "$u" >/dev/null 2>&1 && echo "console password" || echo "no console password")
  mfa=$(aws iam list-mfa-devices --user-name "$u" --query 'length(MFADevices)' --output text)
  pols=$(aws iam list-attached-user-policies --user-name "$u" --query 'AttachedPolicies[].PolicyName' --output text | xargs)
  groups=$(aws iam list-groups-for-user --user-name "$u" --query 'Groups[].GroupName' --output text | xargs)
  info "user $u" "$pw, MFA devices $mfa, policies [${pols:-none}], groups [${groups:-none}]"
  [[ "$pw" == "console password" && "$mfa" == 0 ]] && fail "  $u: console password without MFA" "add MFA or delete the password"
  for k in $(aws iam list-access-keys --user-name "$u" --query 'AccessKeyMetadata[?Status==`Active`].AccessKeyId' --output text); do
    last=$(aws iam get-access-key-last-used --access-key-id "$k" --query 'AccessKeyLastUsed.LastUsedDate' --output text)
    created=$(aws iam list-access-keys --user-name "$u" --query "AccessKeyMetadata[?AccessKeyId=='$k'].CreateDate | [0]" --output text)
    if [[ "$last" == "None" ]]; then
      fail "  $u: active key ${k:0:8}... never used" "created $(age_days "$created") days ago: deactivate it"
    elif (( $(age_days "$last") > KEY_MAX_AGE_DAYS )); then
      fail "  $u: active key ${k:0:8}... unused for $(age_days "$last") days" "deactivate it"
    else
      warn "  $u: active key ${k:0:8}... used $(age_days "$last") days ago" "a long-lived key: replace with a role if I still need it"
    fi
  done
done

echo "== My roles' policies through IAM Access Analyzer's policy validation"
validate() { # validate <label> <policy json> <IDENTITY_POLICY|RESOURCE_POLICY> [resource type]
  local args=(--policy-type "$3" --policy-document "$2" --query 'findings[?findingType!=`SUGGESTION`].[findingType, issueCode]' --output text)
  [[ -n "${4:-}" ]] && args+=(--validate-policy-resource-type "$4")
  local f
  f=$(aws accessanalyzer validate-policy "${args[@]}" 2>&1)
  if [[ -z "$f" ]]; then
    ok "$1"
  elif [[ "$(cut -f2 <<<"$f" | sort -u)" == SPECIFIC_GITHUB_REPO_AND_BRANCH_RECOMMENDED ]]; then
    # A pull_request or environment:production subject has no branch in it. Main only is
    # the production environment's branch rule, and pull requests can't apply anything.
    ok "$1" "repo pinned; the subject is pull_request or environment, which carry no branch"
  elif grep -qE '^ERROR|rror' <<<"$f"; then
    fail "$1" "$(tr '\n\t' '; ' <<<"$f")"
  else
    # Security warnings and warnings: read each one; a wildcard I chose on purpose
    # (for example PassRole limited to my own role path) shows up here too.
    warn "$1" "$(tr '\n\t' '; ' <<<"$f")"
  fi
}
roles=$(aws iam list-roles --query 'Roles[?starts_with(RoleName, `cdebite-`)].RoleName' --output text)
n=0
for r in $roles; do
  n=$((n + 1))
  trust=$(aws iam get-role --role-name "$r" --query Role.AssumeRolePolicyDocument --output json)
  validate "$r: trust policy" "$trust" RESOURCE_POLICY AWS::IAM::AssumeRolePolicyDocument
  for p in $(aws iam list-role-policies --role-name "$r" --query PolicyNames --output text); do
    doc=$(aws iam get-role-policy --role-name "$r" --policy-name "$p" --query PolicyDocument --output json)
    validate "$r: inline $p" "$doc" IDENTITY_POLICY
  done
  for arn in $(aws iam list-attached-role-policies --role-name "$r" --query 'AttachedPolicies[?!starts_with(PolicyArn, `arn:aws:iam::aws:`)].PolicyArn' --output text); do
    v=$(aws iam get-policy --policy-arn "$arn" --query Policy.DefaultVersionId --output text)
    doc=$(aws iam get-policy-version --policy-arn "$arn" --version-id "$v" --query PolicyVersion.Document --output json)
    validate "$r: managed ${arn##*/}" "$doc" IDENTITY_POLICY
  done
done
info "roles reviewed" "$n cdebite-* roles (permission boundaries are ceilings, not grants: skipped)"

echo "== IAM Access Analyzer (anything shared outside my account)"
analyzer=$(aws accessanalyzer list-analyzers --type ACCOUNT --query 'analyzers[?name==`cdebite-account`].arn | [0]' --output text)
if [[ "$analyzer" == arn:* ]]; then
  # Some roles are meant to be assumed from outside: my CI roles by GitHub's OIDC provider,
  # the landing role by Snowflake, and Identity Center's own roles by its SAML provider.
  # Anything else trusted from outside is a finding; roles of my other projects in this
  # account are listed as warnings, since they aren't managed here.
  expected=0 unexpected=0
  while IFS=$'\t' read -r id resource; do
    [[ -z "$id" ]] && continue
    principals=$(aws accessanalyzer get-finding-v2 --analyzer-arn "$analyzer" --id "$id" --output json |
      jq -r '[.findingDetails[]?.externalAccessDetails.principal // {} | to_entries[] | "\(.key)=\(.value)"] | unique | join(",")')
    case "$resource" in
      *:role/cdebite-github-*)
        [[ "$principals" == Federated=*token.actions.githubusercontent.com && "$principals" != *,* ]] &&
          { expected=$((expected + 1)); continue; } ;;
      *:role/cdebite/cdebite-snowflake-landing)
        [[ "$principals" == AWS=* && "$principals" != *,* && "$principals" != *"$ACCOUNT"* ]] &&
          { expected=$((expected + 1)); continue; } ;;
      *:role/aws-reserved/sso.amazonaws.com/*)
        [[ "$principals" == Federated=*saml-provider/AWSSSO_* && "$principals" != *,* ]] &&
          { expected=$((expected + 1)); continue; } ;;
      *:role/cdebite*) ;;
      *)
        warn "not managed here: ${resource##*:}" "trusts ${principals:-?}"
        continue ;;
    esac
    unexpected=$((unexpected + 1))
    fail "unexpected external access: ${resource##*:}" "trusts ${principals:-?}"
  done < <(aws accessanalyzer list-findings-v2 --analyzer-arn "$analyzer" \
    --filter '{"status": {"eq": ["ACTIVE"]}}' --query 'findings[].[id, resource]' --output text)
  if ((unexpected == 0)); then
    ok "no unexpected external access" "$expected expected (GitHub OIDC, Snowflake, Identity Center)"
  fi
else
  fail "analyzer cdebite-account exists" "apply infra/account"
fi

echo "== Checkov checks I skip (each with its reason)"
skips=$(git grep -h -o 'checkov:skip=[A-Z_0-9]*:.*' -- '*.tf' 'docker/Dockerfile' '.github/workflows/*' | sed 's/^checkov:skip=//' | sort)
info "skipped checks" "$(wc -l <<<"$skips" | tr -d ' ') in the repo"
while IFS= read -r line; do
  printf "      %-14s %s\n" "${line%%:*}" "${line#*:}"
done <<<"$skips"
noreason=$(git grep -n 'checkov:skip=[A-Z_0-9]*$' -- '*.tf' | head -3)
[[ -z "$noreason" ]] && ok "every skip has a reason" || fail "every skip has a reason" "$noreason"

echo "== Cost"
budgets=$(aws budgets describe-budgets --account-id "$ACCOUNT" --output json 2>/dev/null | jq -c '.Budgets // []')
nb=$(jq length <<<"$budgets")
info "budgets in the account" "$nb: $(jq -r 'map(.BudgetName) | join(", ")' <<<"$budgets")"
b=$(jq -c '.[] | select(.BudgetName == "cdebite-monthly")' <<<"$budgets")
if [[ -n "$b" ]]; then
  ok "budget cdebite-monthly (Terraform)" "$(jq -r '"limit \(.BudgetLimit.Amount | tonumber) USD, spent \(.CalculatedSpend.ActualSpend.Amount // "0" | tonumber | . * 100 | round / 100), forecast \(.CalculatedSpend.ForecastedSpend.Amount // "0" | tonumber | . * 100 | round / 100)"' <<<"$b")"
  (( nb > 1 )) && warn "older budget(s) besides cdebite-monthly" "delete them in the Billing console once alerts arrive by email"
else
  fail "budget cdebite-monthly (Terraform)" "apply infra/account"
fi
topic="arn:aws:sns:$REGION:$ACCOUNT:cdebite-budget-alerts"
subs=$(aws sns list-subscriptions-by-topic --topic-arn "$topic" --query 'Subscriptions[].[Protocol, SubscriptionArn]' --output text 2>/dev/null)
if grep -q '^email.*arn:aws:sns' <<<"$subs"; then
  ok "budget alerts reach a confirmed email subscription"
elif grep -q PendingConfirmation <<<"$subs"; then
  fail "budget alerts reach a confirmed email subscription" "click the link in AWS's confirmation email"
else
  fail "budget alerts reach a confirmed email subscription" "subscribe: see infra/README.md"
fi
start=$(date -u +%Y-%m-01)
end=$(date -u -d tomorrow +%F)
[[ "$start" == "$end" ]] && end=$(date -u -d "$start +1 day" +%F)
ce=$(aws ce get-cost-and-usage --region us-east-1 --time-period "Start=$start,End=$end" --granularity MONTHLY \
  --metrics UnblendedCost --group-by Type=DIMENSION,Key=SERVICE --output json 2>/dev/null)
if [[ -n "$ce" ]]; then
  total=$(jq -r '[.ResultsByTime[0].Groups[].Metrics.UnblendedCost.Amount | tonumber] | add // 0 | . * 100 | round / 100' <<<"$ce")
  info "this month so far (Cost Explorer, up to a day behind)" "$total USD"
  jq -r '.ResultsByTime[0].Groups | map({s: .Keys[0], a: (.Metrics.UnblendedCost.Amount | tonumber)}) | sort_by(-.a) | .[:8][]
    | select(.a >= 0.01) | "      \(.s): \(.a * 100 | round / 100) USD"' <<<"$ce"
  tagged=$(aws ce get-cost-and-usage --region us-east-1 --time-period "Start=$start,End=$end" --granularity MONTHLY \
    --metrics UnblendedCost --group-by Type=TAG,Key=Component --output json 2>/dev/null \
    | jq -r '.ResultsByTime[0].Groups | map("\(.Keys[0] | sub("Component\\$"; "") | if . == "" then "(untagged)" else . end) \(.Metrics.UnblendedCost.Amount | tonumber | . * 100 | round / 100)") | join(", ")')
  info "by Component tag" "${tagged:-none yet}"
else
  warn "Cost Explorer" "not readable (is it enabled for the account?)"
fi

echo
if [[ "$FAILED" == 0 ]]; then
  echo "ALL OK (read the WARN lines: they are my call, not failures)"
else
  echo "SOME CHECKS FAILED (see FAIL lines above)"
  exit 1
fi
