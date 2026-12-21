#!/usr/bin/env bash
# Prints bootstrap.sql with my role ARNs and credit quota filled in.
#
#   bash infra/snowflake/bootstrap/render-bootstrap.sh            # quota 30 credits a month
#   bash infra/snowflake/bootstrap/render-bootstrap.sh 20 | clip.exe   # WSL: straight to the Windows clipboard
#
# Needs aws sso login.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
quota="${1:-30}"
[[ "$quota" =~ ^[0-9]+$ ]] || { echo "Credit quota must be a whole number, got: $quota" >&2; exit 1; }

caller=$(aws sts get-caller-identity --query Arn --output text)
plan_arn=$(aws iam get-role --role-name cdebite-github-plan --query Role.Arn --output text)
apply_arn=$(aws iam get-role --role-name cdebite-github-apply --query Role.Arn --output text)
admin_arn=$(aws iam list-roles --path-prefix /aws-reserved/sso.amazonaws.com/ \
  --query "Roles[?starts_with(RoleName, 'AWSReservedSSO_AdministratorAccess_')].Arn" --output text)

if [[ -z "$admin_arn" || "$admin_arn" == *$'\t'* ]]; then
  echo "Expected exactly one AdministratorAccess SSO role, found: '${admin_arn}'" >&2
  exit 1
fi

admin_name=${admin_arn##*/}
if [[ "$caller" != *":assumed-role/${admin_name}/"* ]]; then
  echo "Signed in as ${caller}, not ${admin_name}. Run aws sso login with my admin profile first." >&2
  exit 1
fi

# Snowflake reads the segment after "role/" as the role name, so drop the SSO path.
admin_arn="${admin_arn%%:role/*}:role/${admin_name}"

echo "Filled in: plan ${plan_arn##*/}, apply ${apply_arn##*/}, admin ${admin_name}, quota ${quota} credits/month" >&2

sed -e "s|{{PLAN_ROLE_ARN}}|${plan_arn}|g" \
    -e "s|{{APPLY_ROLE_ARN}}|${apply_arn}|g" \
    -e "s|{{ADMIN_ROLE_ARN}}|${admin_arn}|g" \
    -e "s|{{CREDIT_QUOTA}}|${quota}|g" \
    infra/snowflake/bootstrap/bootstrap.sql
