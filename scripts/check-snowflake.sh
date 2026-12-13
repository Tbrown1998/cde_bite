#!/usr/bin/env bash
# CDEBite check: my Snowflake account matches infra/snowflake and the landing trust works.
#   - CI is wired to plan and apply the snowflake stack after iam, as CI_TERRAFORM_PLAN / _APPLY
#   - Snowflake's landing role trusts only Snowflake's AWS user for my account, with my external ID
#   - I can sign in from my laptop with my AWS session (no Snowflake password)
#   - warehouse, credit monitor, databases, managed access schemas, role grants, the Airflow
#     user, its network policy and the storage integration match their design
#   - LOADER can list landing through the stage, and the other roles can't
#   - a login as AIRFLOW_HOST from my laptop is refused because of its IP
#   - Terraform matches Snowflake and AWS (no drift)
# Run from anywhere inside the repo:  bash scripts/check-snowflake.sh
# Needs: aws sso login as my admin role, jq, terraform, uv.
# Writes one tiny file to landing (_checks/, kept), and adds then removes a one-day
# test token on AIRFLOW_HOST.
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
REGION="eu-central-1"
export AWS_REGION="$REGION"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }

echo "== Tools and sign-ins"
caller=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
[[ -n "$caller" ]] && ok "AWS session" "${caller##*/}" || { fail "AWS session" "run: aws sso login"; exit 1; }
[[ "$caller" == *":assumed-role/AWSReservedSSO_AdministratorAccess_"* ]] \
  && ok "signed in as my admin role" || fail "signed in as my admin role" "LAPTOP_ADMIN only maps to it"
for t in jq terraform uv curl; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done

echo "== Files"
for f in infra/snowflake/main.tf infra/snowflake/providers.tf infra/snowflake/databases.tf \
         infra/snowflake/roles.tf infra/snowflake/users.tf infra/snowflake/integration.tf \
         infra/snowflake/.terraform.lock.hcl infra/snowflake/bootstrap/bootstrap.sql \
         scripts/render-snowflake-bootstrap.sh scripts/check_snowflake.py; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done
STAGE_EXPECTED=0
[[ -f infra/snowflake/stage.tf ]] && STAGE_EXPECTED=1
[[ "$STAGE_EXPECTED" == "1" ]] && ok "infra/snowflake/stage.tf" || info "infra/snowflake/stage.tf" "comes with the landing trust change"

echo "== CI wiring"
wf=.github/workflows/terraform.yml
order=$(sed -nE "s/^[[:space:]]*APPLY_STACKS: '(.*)'/\1/p" "$wf" | jq -r 'join(" ")')
[[ "$order" == "account network storage iam snowflake" || "$order" == "account network storage iam snowflake "* ]] \
  && ok "apply order: snowflake right after iam" || fail "apply order" "$order"
grep -Eq "stack: \[.*\bsnowflake\b.*\]" "$wf" && ok "snowflake in the plan matrix" || fail "snowflake in the plan matrix"
grep -q "SNOWFLAKE_USER: CI_TERRAFORM_PLAN" "$wf" && ok "plan jobs sign in as CI_TERRAFORM_PLAN" || fail "plan jobs sign in as CI_TERRAFORM_PLAN"
grep -q "SNOWFLAKE_USER: CI_TERRAFORM_APPLY" "$wf" && ok "apply jobs sign in as CI_TERRAFORM_APPLY" || fail "apply jobs sign in as CI_TERRAFORM_APPLY"
aws iam get-role-policy --role-name cdebite-github-apply --policy-name write-terraform-state --query PolicyDocument --output json 2>/dev/null \
  | grep -q "snowflake/terraform.tfstate" && ok "apply role can write snowflake state" || fail "apply role can write snowflake state" "apply infra/ci from the laptop"
if command -v gh >/dev/null; then
  run=$(gh run list --workflow terraform.yml --branch main --limit 1 --json conclusion,displayTitle,createdAt \
    --jq '.[0] | "\(.conclusion) \(.createdAt[0:16]) \(.displayTitle)"' 2>/dev/null)
  [[ "$run" == success* ]] && ok "last Terraform run on main" "${run:0:60}" || info "last Terraform run on main" "${run:-unknown}"
fi

echo "== Terraform outputs"
for s in network storage iam snowflake; do
  terraform -chdir="infra/$s" init -backend-config=../backend.hcl -input=false >/dev/null 2>&1 || fail "infra/$s init"
done
egress_ip=$(terraform -chdir=infra/network output -raw nat_egress_ip 2>/dev/null)
landing=$(terraform -chdir=infra/storage output -raw landing_bucket 2>/dev/null)
landing_role=$(terraform -chdir=infra/iam output -raw snowflake_role_arn 2>/dev/null)
airflow_role=$(terraform -chdir=infra/iam output -raw airflow_host_role_arn 2>/dev/null)
external_id=$(terraform -chdir=infra/iam output -raw snowflake_external_id 2>/dev/null)
sf_user_arn=$(terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn 2>/dev/null)
for v in egress_ip landing landing_role airflow_role external_id; do
  [[ -n "${!v}" ]] || { fail "output $v" "missing"; exit 1; }
done
ok "egress IP / landing bucket" "$egress_ip / $landing"
[[ -n "$sf_user_arn" ]] && ok "Snowflake stack applied" "storage user ${sf_user_arn##*:}" \
  || { fail "Snowflake stack applied" "no outputs yet: merge and approve the snowflake apply"; exit 1; }

echo "== Landing trust (AWS side)"
trust=$(aws iam get-role --role-name cdebite-snowflake-landing --query Role.AssumeRolePolicyDocument --output json 2>/dev/null)
principal=$(jq -r '[.Statement[].Principal.AWS] | flatten | join(" ")' <<<"$trust")
ext=$(jq -r '[.Statement[].Condition.StringEquals["sts:ExternalId"]] | flatten | join(" ")' <<<"$trust")
[[ "$ext" == "$external_id" ]] && ok "trust needs my external ID" || fail "trust needs my external ID" "$ext"
if [[ "$principal" == "$sf_user_arn" ]]; then
  ok "trusts only Snowflake's AWS user" "${sf_user_arn##*:}"
elif [[ "$STAGE_EXPECTED" == "1" ]]; then
  fail "trusts only Snowflake's AWS user" "$principal (set snowflake_iam_user_arn in infra/iam/terraform.tfvars)"
else
  info "trusts only Snowflake's AWS user" "not yet: still $principal"
fi
grep -q "$sf_user_arn" infra/iam/terraform.tfvars 2>/dev/null \
  && ok "infra/iam/terraform.tfvars has Snowflake's user" \
  || { [[ "$STAGE_EXPECTED" == "1" ]] && fail "infra/iam/terraform.tfvars has Snowflake's user" || info "infra/iam/terraform.tfvars has Snowflake's user" "not yet"; }

echo "== Test file in landing"
if aws s3api head-object --bucket "$landing" --key _checks/snowflake-stage-check.txt >/dev/null 2>&1; then
  ok "_checks/snowflake-stage-check.txt" "already there"
else
  printf 'Written by scripts/check-snowflake.sh so the Snowflake stage has a file to list.\n' \
    | aws s3 cp - "s3://${landing}/_checks/snowflake-stage-check.txt" --only-show-errors \
    && ok "_checks/snowflake-stage-check.txt" "written" || fail "_checks/snowflake-stage-check.txt" "upload failed"
fi
my_ip=$(curl -s --max-time 5 https://checkip.amazonaws.com || true)
info "this laptop's public IP" "${my_ip:-unknown} (not $egress_ip, so AIRFLOW_HOST must be refused)"

# The Snowflake driver and Terraform both sign in with my AWS session as LAPTOP_ADMIN.
eval "$(aws configure export-credentials --format env)"
export SNOWFLAKE_USER=LAPTOP_ADMIN
account="$(sed -nE 's/^snowflake_organization_name *= *"(.*)"/\1/p' infra/snowflake/terraform.tfvars)-$(sed -nE 's/^snowflake_account_name *= *"(.*)"/\1/p' infra/snowflake/terraform.tfvars)"

SNOWFLAKE_ACCOUNT="$account" EXPECT_EGRESS_IP="$egress_ip" EXPECT_LANDING_BUCKET="$landing" \
EXPECT_LANDING_ROLE_ARN="$landing_role" EXPECT_EXTERNAL_ID="$external_id" \
EXPECT_AIRFLOW_ROLE_ARN="${airflow_role%%:role/*}:role/${airflow_role##*/}" EXPECT_STAGE="$STAGE_EXPECTED" \
  uv run --no-project --quiet --with 'snowflake-connector-python>=4.0' python scripts/check_snowflake.py || FAILED=1

echo "== Terraform matches Snowflake and AWS (no drift)"
for stack in snowflake iam ci; do
  terraform -chdir="infra/$stack" init -backend-config=../backend.hcl -input=false >/dev/null 2>&1 || { fail "infra/$stack init"; continue; }
  terraform -chdir="infra/$stack" plan -lock=false -detailed-exitcode -input=false >/tmp/snowflake-check-plan-$stack.log 2>&1
  case $? in
    0) ok "infra/$stack: no changes" ;;
    2) fail "infra/$stack: no changes" "plan shows changes: see /tmp/snowflake-check-plan-$stack.log" ;;
    *) fail "infra/$stack: no changes" "plan failed: see /tmp/snowflake-check-plan-$stack.log" ;;
  esac
done

echo "== Cost"
info "always on" "0 USD: the warehouse bills per second only while it runs"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run pre-commit run --all-files >/tmp/precommit-snowflake-check.log 2>&1 \
  && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "see /tmp/precommit-snowflake-check.log"

echo
if [[ "$FAILED" != "0" ]]; then echo "SOME CHECKS FAILED (see FAIL lines)"; exit 1; fi
if [[ "$STAGE_EXPECTED" == "0" ]]; then echo "SNOWFLAKE OK (stage checks wait for the landing trust change)"; exit 0; fi
echo "ALL OK"
