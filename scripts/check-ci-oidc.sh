#!/usr/bin/env bash
# CDEBite check: GitHub Actions signs in to AWS with OIDC, each CI role can do its
# job and nothing more, the production approval gate works, and CI has applied
# the account guardrails.
# Run from anywhere inside the repo:  bash scripts/check-ci-oidc.sh
# Needs: aws sso login (profile in AWS_PROFILE), gh auth status green, jq.
# Read-only: the IAM policy simulator only evaluates policies, it changes nothing.
set -uo pipefail

ok()   { printf "  %-52s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-52s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
FAILED=0
REPO="Tbrown1998/cde_bite"
OWNER="Tbrown1998"
REGION="eu-central-1"
RULESET_ID=28897012
ACTIONS_APP_ID=15368

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }

echo "== Tools and sign-ins"
acct=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
[[ -n "$acct" ]] && ok "AWS session" "account $acct" || { fail "AWS session" "run: aws sso login"; echo "Can't continue without AWS."; exit 1; }
gh auth status >/dev/null 2>&1 && ok "gh signed in" || fail "gh signed in" "run: gh auth login"
command -v jq >/dev/null && ok "jq installed" || { fail "jq installed" "sudo apt install jq"; exit 1; }

echo "== Files"
for f in infra/ci/main.tf infra/ci/boundary.tf infra/ci/policies.tf infra/ci/terraform.tfvars \
         infra/ci/.terraform.lock.hcl infra/account/main.tf infra/account/.terraform.lock.hcl \
         infra/github/ci.tf .github/workflows/quality.yml .github/workflows/terraform.yml \
         scripts/ci/post-plan.sh scripts/ci/plan-fingerprint.sh; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done

echo "== OIDC provider"
OIDC_ARN="arn:aws:iam::${acct}:oidc-provider/token.actions.githubusercontent.com"
cid=$(aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$OIDC_ARN" --query 'ClientIDList' --output text 2>/dev/null)
[[ "$cid" == "sts.amazonaws.com" ]] && ok "token.actions.githubusercontent.com" "audience sts.amazonaws.com" || fail "token.actions.githubusercontent.com" "${cid:-missing}"

echo "== Token subject (what GitHub sends vs what the roles accept)"
gh_sub=$(gh api "repos/$REPO/actions/oidc/customization/sub" 2>/dev/null)
owner_id=$(gh api "users/$OWNER" --jq .id 2>/dev/null)
repo_id=$(gh api "repos/$REPO" --jq .id 2>/dev/null)
echo "    GitHub says: ${gh_sub:-unreadable}"
terraform -chdir=infra/ci init -backend-config=../backend.hcl -input=false >/dev/null 2>&1
expected_prefix=$(terraform -chdir=infra/ci output -raw oidc_subject_prefix 2>/dev/null)
if [[ -z "$expected_prefix" ]]; then
  fail "infra/ci output oidc_subject_prefix" "run terraform init in infra/ci"
else
  ok "roles accept prefix" "$expected_prefix"
  if [[ "$expected_prefix" == "repo:${OWNER}@${owner_id}/cde_bite@${repo_id}" || "$expected_prefix" == "repo:${OWNER}/cde_bite" ]]; then
    ok "prefix uses my real owner and repo IDs" "owner $owner_id, repo $repo_id"
  else
    fail "prefix uses my real owner and repo IDs" "GitHub IDs: owner $owner_id, repo $repo_id"
  fi
fi

echo "== CI roles"
BOUNDARY_ARN="arn:aws:iam::${acct}:policy/cdebite-ci-boundary"
declare -A WANT_SUBS=(
  [cdebite-github-plan]="${expected_prefix}:pull_request ${expected_prefix}:ref:refs/heads/main"
  [cdebite-github-apply]="${expected_prefix}:environment:production"
  [cdebite-github-image]="${expected_prefix}:ref:refs/heads/main"
  [cdebite-github-dbt]="${expected_prefix}:pull_request"
)
for role in cdebite-github-plan cdebite-github-apply cdebite-github-image cdebite-github-dbt; do
  r=$(aws iam get-role --role-name "$role" --output json 2>/dev/null)
  if [[ -z "$r" ]]; then fail "$role" "missing"; continue; fi
  b=$(jq -r '.Role.PermissionsBoundary.PermissionsBoundaryArn // "none"' <<<"$r")
  [[ "$b" == "$BOUNDARY_ARN" ]] && ok "$role: boundary cdebite-ci-boundary" || fail "$role: boundary cdebite-ci-boundary" "$b"
  m=$(jq -r '.Role.MaxSessionDuration' <<<"$r")
  [[ "$m" == "3600" ]] && ok "$role: max session 1 hour" || fail "$role: max session 1 hour" "$m s"
  trust=$(jq -c '.Role.AssumeRolePolicyDocument' <<<"$r")
  nst=$(jq '.Statement | length' <<<"$trust")
  fed=$(jq -r '.Statement[0].Principal.Federated' <<<"$trust")
  act=$(jq -r '.Statement[0].Action' <<<"$trust")
  aud=$(jq -r '.Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:aud"]' <<<"$trust")
  [[ "$nst" == "1" && "$fed" == "$OIDC_ARN" && "$act" == "sts:AssumeRoleWithWebIdentity" && "$aud" == "sts.amazonaws.com" ]] \
    && ok "$role: trusts GitHub OIDC only, audience STS" || fail "$role: trusts GitHub OIDC only, audience STS" "$trust"
  got=$(jq -r '.Statement[0].Condition.StringEquals["token.actions.githubusercontent.com:sub"] | if type=="array" then .[] else . end' <<<"$trust" | sort | tr '\n' ' ')
  want=$(tr ' ' '\n' <<<"${WANT_SUBS[$role]}" | grep -v '^$' | sort | tr '\n' ' ')
  like=$(jq -r '.Statement[0].Condition.StringLike // empty' <<<"$trust")
  [[ "$got" == "$want" && -z "$like" ]] && ok "$role: exact subjects, no wildcards" "${got% }" || fail "$role: exact subjects, no wildcards" "got: $got"
done

echo "== Permissions (IAM policy simulator, boundary included)"
BUCKET=$(sed -nE 's/^[[:space:]]*bucket[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' infra/backend.hcl 2>/dev/null)
KEY_ARN=$(aws kms describe-key --key-id alias/cdebite-tfstate --query KeyMetadata.Arn --output text 2>/dev/null)
S3="arn:aws:s3:::${BUCKET}"
# expect <role> <allowed|denied> <action> <resource> [region] [label]
expect() {
  local role=$1 want=$2 action=$3 resource=$4 region=${5:-$REGION} label=${6:-}
  local got
  got=$(aws iam simulate-principal-policy \
    --policy-source-arn "arn:aws:iam::${acct}:role/${role}" \
    --action-names "$action" --resource-arns "$resource" \
    --context-entries "ContextKeyName=aws:RequestedRegion,ContextKeyValues=${region},ContextKeyType=string" \
    --query 'EvaluationResults[0].EvalDecision' --output text 2>/dev/null)
  local verb="can"; [[ "$want" == "denied" ]] && verb="can't"
  local name="${role#cdebite-github-}: ${verb} ${label:-$action}"
  if [[ "$want" == "allowed" && "$got" == "allowed" ]] || [[ "$want" == "denied" && "$got" == *Deny* ]]; then
    ok "$name" "$got"
  else
    fail "$name" "${got:-simulator error}"
  fi
}
expect cdebite-github-plan  allowed s3:GetObject   "${S3}/bootstrap/terraform.tfstate"  "$REGION" "read bootstrap state"
expect cdebite-github-plan  allowed kms:Decrypt    "$KEY_ARN"                           "$REGION" "decrypt state"
expect cdebite-github-plan  denied  s3:PutObject   "${S3}/account/terraform.tfstate"    "$REGION" "write any state"
expect cdebite-github-plan  denied  s3:PutObject   "${S3}/account/terraform.tfstate.tflock" "$REGION" "take a state lock"
expect cdebite-github-plan  denied  ec2:EnableEbsEncryptionByDefault "*"                "$REGION" "change AWS"
expect cdebite-github-plan  denied  ssm:GetParameter "arn:aws:ssm:${REGION}:${acct}:parameter/cdebite/shared/slack/alerts_webhook_url" "$REGION" "read SSM secrets"
expect cdebite-github-plan  allowed ssm:GetParameter "arn:aws:ssm:${REGION}::parameter/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64" "$REGION" "read public AMI parameter"
expect cdebite-github-plan  denied  s3:GetObject   "arn:aws:s3:::cde-capstone-project/cdebite/app_events/x.parquet" "$REGION" "read data files"
expect cdebite-github-apply allowed s3:PutObject   "${S3}/account/terraform.tfstate"    "$REGION" "write account state"
expect cdebite-github-apply allowed s3:DeleteObject "${S3}/account/terraform.tfstate.tflock" "$REGION" "release account lock"
expect cdebite-github-apply denied  s3:PutObject   "${S3}/bootstrap/terraform.tfstate"  "$REGION" "write bootstrap state"
expect cdebite-github-apply denied  s3:PutObject   "${S3}/ci/terraform.tfstate"         "$REGION" "write ci state"
expect cdebite-github-apply allowed ec2:EnableEbsEncryptionByDefault "*"                "$REGION" "turn on EBS default encryption"
expect cdebite-github-apply denied  ec2:DisableEbsEncryptionByDefault "*"               "$REGION" "turn off EBS default encryption"
expect cdebite-github-apply denied  ec2:EnableEbsEncryptionByDefault "*"                "us-east-1" "act outside Frankfurt"
expect cdebite-github-apply denied  iam:PutRolePolicy "arn:aws:iam::${acct}:role/cdebite-github-apply" "$REGION" "edit its own role"
expect cdebite-github-apply denied  iam:CreatePolicyVersion "$BOUNDARY_ARN"            "$REGION" "edit the boundary"
expect cdebite-github-apply denied  iam:CreateAccessKey "arn:aws:iam::${acct}:user/anyone" "$REGION" "create access keys"
expect cdebite-github-apply denied  s3:DeleteBucket "$S3"                               "$REGION" "delete the state bucket"
expect cdebite-github-apply denied  s3:DeleteObjectVersion "${S3}/account/terraform.tfstate" "$REGION" "delete state history"
expect cdebite-github-apply denied  kms:ScheduleKeyDeletion "$KEY_ARN"                  "$REGION" "delete the state key"
expect cdebite-github-image allowed ecr:PutImage   "arn:aws:ecr:${REGION}:${acct}:repository/cdebite-airflow" "$REGION" "push to cdebite-airflow"
expect cdebite-github-image denied  ecr:PutImage   "arn:aws:ecr:${REGION}:${acct}:repository/other" "$REGION" "push anywhere else"
expect cdebite-github-image denied  s3:GetObject   "${S3}/ci/terraform.tfstate"         "$REGION" "read state"
expect cdebite-github-dbt   denied  s3:GetObject   "${S3}/snowflake/terraform.tfstate"  "$REGION" "read state"
expect cdebite-github-dbt   denied  s3:GetObject   "arn:aws:s3:::cdebite-landing-2ffeba90/x.parquet" "$REGION" "read landing files"
expect cdebite-github-dbt   denied  ssm:GetParameter "arn:aws:ssm:${REGION}:${acct}:parameter/cdebite/shared/slack/alerts_webhook_url" "$REGION" "read SSM secrets"
expect cdebite-github-dbt   denied  ecr:PutImage   "arn:aws:ecr:${REGION}:${acct}:repository/cdebite-airflow" "$REGION" "push images"
n=$(aws iam list-attached-role-policies --role-name cdebite-github-dbt --query 'length(AttachedPolicies)' --output text 2>/dev/null)
i=$(aws iam list-role-policies --role-name cdebite-github-dbt --query 'length(PolicyNames)' --output text 2>/dev/null)
[[ "$n" == "0" && "$i" == "0" ]] && ok "dbt: no AWS permissions at all" "0 attached, 0 inline" || fail "dbt: no AWS permissions at all" "${n:-?} attached, ${i:-?} inline"

echo "== GitHub: production environment and secrets"
env_json=$(gh api "repos/$REPO/environments/production" 2>/dev/null)
if [[ -z "$env_json" ]]; then
  fail "environment production" "missing"
else
  rv=$(jq -r '.protection_rules[] | select(.type=="required_reviewers") | .reviewers[].reviewer.login' <<<"$env_json")
  [[ "$rv" == *"$OWNER"* ]] && ok "production: I must approve" "$rv" || fail "production: I must approve" "${rv:-no reviewers}"
  bp=$(jq -r '[.can_admins_bypass, .deployment_branch_policy.custom_branch_policies] | @tsv' <<<"$env_json")
  [[ "$bp" == $'false\ttrue' ]] && ok "production: admins can't bypass, branch policy on" || fail "production: admins can't bypass, branch policy on" "$bp"
fi
branches=$(gh api "repos/$REPO/environments/production/deployment-branch-policies" --jq '[.branch_policies[].name] | join(",")' 2>/dev/null)
[[ "$branches" == "main" ]] && ok "production: deploys from main only" || fail "production: deploys from main only" "${branches:-none}"
secrets=$(gh api "repos/$REPO/actions/secrets" --jq '[.secrets[].name] | join(",")' 2>/dev/null)
for s in AWS_PLAN_ROLE_ARN AWS_IMAGE_ROLE_ARN; do
  [[ ",$secrets," == *",$s,"* ]] && ok "repo secret $s" || fail "repo secret $s" "missing"
done
[[ ",$secrets," == *",AWS_APPLY_ROLE_ARN,"* ]] && fail "AWS_APPLY_ROLE_ARN not a repo secret" "it belongs to the production environment only" || ok "AWS_APPLY_ROLE_ARN not a repo secret"
esec=$(gh api "repos/$REPO/environments/production/secrets" --jq '[.secrets[].name] | join(",")' 2>/dev/null)
[[ ",$esec," == *",AWS_APPLY_ROLE_ARN,"* ]] && ok "production secret AWS_APPLY_ROLE_ARN" || fail "production secret AWS_APPLY_ROLE_ARN" "missing"
gh api "repos/$REPO/vulnerability-alerts" >/dev/null 2>&1 && ok "Dependabot alerts on" || fail "Dependabot alerts on" "off"

echo "== GitHub: required status checks on main"
rc=$(gh api "repos/$REPO/rulesets/$RULESET_ID" --jq '.rules[] | select(.type=="required_status_checks") | .parameters' 2>/dev/null)
if [[ -z "$rc" ]]; then
  fail "ruleset protect-main: required_status_checks" "missing"
else
  [[ "$(jq -r .strict_required_status_checks_policy <<<"$rc")" == "true" ]] && ok "branch must be up to date with main" || fail "branch must be up to date with main"
  for c in quality-gates secret-scan terraform-plan image-build dbt-pr-build; do
    app=$(jq -r --arg c "$c" '.required_status_checks[] | select(.context==$c) | .integration_id' <<<"$rc")
    [[ "$app" == "$ACTIONS_APP_ID" ]] && ok "required check $c" "from GitHub Actions only" || fail "required check $c" "${app:-missing}"
  done
fi

echo "== Account guardrails (applied by CI)"
pab=$(aws s3control get-public-access-block --account-id "$acct" \
  --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text 2>/dev/null)
[[ "$pab" == $'True\tTrue\tTrue\tTrue' ]] && ok "S3 public access blocked account-wide" || fail "S3 public access blocked account-wide" "${pab:-not set}"
ebs=$(aws ec2 get-ebs-encryption-by-default --region "$REGION" --query EbsEncryptionByDefault --output text 2>/dev/null)
[[ "$ebs" == "True" ]] && ok "EBS encryption by default (Frankfurt)" || fail "EBS encryption by default (Frankfurt)" "${ebs:-unreadable}"
aa=$(aws accessanalyzer get-analyzer --analyzer-name cdebite-account --region "$REGION" --query 'analyzer.[type,status]' --output text 2>/dev/null)
[[ "$aa" == $'ACCOUNT\tACTIVE' ]] && ok "IAM Access Analyzer cdebite-account" "$aa" || fail "IAM Access Analyzer cdebite-account" "${aa:-missing}"
for t in Project Environment Component; do
  st=$(aws ce list-cost-allocation-tags --tag-keys "$t" --type UserDefined --query 'CostAllocationTags[0].Status' --output text 2>/dev/null)
  [[ "$st" == "Active" ]] && ok "cost allocation tag $t" "Active" || fail "cost allocation tag $t" "${st:-not found}"
done
mb=$(aws iam list-attached-role-policies --role-name cdebite-github-apply --query 'AttachedPolicies[].PolicyName' --output text 2>/dev/null)
mb=$(tr -s '\t ' '\n' <<<"$mb" | LC_ALL=C sort | xargs)
# Sorted names: AWS managed ReadOnlyAccess plus only my own cdebite-ci-stack-* policies.
extra=$(tr ' ' '\n' <<<"$mb" | grep -vx ReadOnlyAccess | grep -vx 'cdebite-ci-stack-[a-z-]*' | xargs)
[[ " $mb " == *" ReadOnlyAccess "* && -z "$extra" ]] && ok "apply role: only ReadOnlyAccess (+ my cdebite-ci-stack-* policies) attached" "$mb" \
  || fail "apply role: only ReadOnlyAccess (+ my cdebite-ci-stack-* policies) attached" "$mb"

echo "== CI evidence (runs on GitHub)"
run=$(gh api "repos/$REPO/actions/workflows/terraform.yml/runs?branch=main&event=push&per_page=1" \
  --jq '.workflow_runs[0] | [.conclusion, .html_url] | @tsv' 2>/dev/null)
[[ "$run" == success* ]] && ok "last Terraform run on main succeeded" "${run#*$'\t'}" || fail "last Terraform run on main succeeded" "${run:-no runs}"
dep=$(gh api "repos/$REPO/deployments?environment=production&per_page=1" --jq '.[0].statuses_url' 2>/dev/null)
dst=$( [[ -n "$dep" ]] && gh api "$dep" --jq '.[0].state' 2>/dev/null )
[[ "$dst" == "success" ]] && ok "an approved apply reached production" || fail "an approved apply reached production" "${dst:-no deployment yet}"
found=""
for pr in $(gh api "repos/$REPO/pulls?state=closed&per_page=10" --jq '.[].number' 2>/dev/null); do
  if gh api "repos/$REPO/issues/$pr/comments?per_page=100" --jq '.[].body' 2>/dev/null | grep -q '<!-- terraform-plan:'; then
    found=$pr; break
  fi
done
[[ -n "$found" ]] && ok "a PR shows the plan as a comment" "PR #$found" || fail "a PR shows the plan as a comment" "none in the last 10 PRs"
gh api "repos/$REPO/issues/comments?per_page=100&sort=created&direction=desc" --jq '.[].body' 2>/dev/null \
  | grep -q "$acct" && fail "account ID kept out of PR comments" "found in a comment" || ok "account ID kept out of PR comments"

echo "== No drift (laptop plan matches AWS and GitHub)"
for s in ci account github; do
  if ! terraform -chdir="infra/$s" init -backend-config=../backend.hcl -input=false >/tmp/ci-check-init-"$s".log 2>&1; then
    fail "infra/$s init" "see /tmp/ci-check-init-$s.log"; continue
  fi
  terraform -chdir="infra/$s" plan -detailed-exitcode -input=false -lock-timeout=60s >/tmp/ci-check-plan-"$s".log 2>&1
  case $? in
    0) ok "infra/$s: no changes" ;;
    2) fail "infra/$s: no changes" "drift, see /tmp/ci-check-plan-$s.log" ;;
    *) fail "infra/$s: no changes" "plan error, see /tmp/ci-check-plan-$s.log" ;;
  esac
done

echo "== Quality gates"
if SKIP=no-commit-to-branch uv run pre-commit run --all-files >/tmp/precommit-ci-check.log 2>&1; then
  ok "pre-commit run --all-files"
else
  fail "pre-commit run --all-files" "see /tmp/precommit-ci-check.log"
fi

echo
[[ $FAILED -eq 0 ]] && echo "CI and OIDC check: ALL OK" || echo "CI and OIDC check: some checks FAILED"
exit $FAILED
