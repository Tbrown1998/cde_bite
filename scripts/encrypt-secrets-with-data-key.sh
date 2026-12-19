#!/usr/bin/env bash
# Re-encrypts my SSM secrets with my own data key (alias/cdebite-data) instead of
# the AWS managed key aws/ssm.
#
# Why: any principal in the account that can call ssm:GetParameter can decrypt an
# aws/ssm secret. With my key, a role also needs kms:Decrypt on my key, for that
# parameter's ARN, so each host can decrypt only the secrets named in infra/modules/iam.
#
# How: for each SecureString under /cdebite/ still on another key, the script
# reads the value, deletes the parameter and creates it again on my key, with the
# same description and tags. Deleting (instead of overwriting) also removes the old
# versions, which were encrypted with aws/ssm and stay readable through the history.
# The value only ever sits in memory (/dev/shm, readable by me only) and is
# compared after the move; if anything fails, the script stops and says how to restore it.
#
# Run from anywhere inside the repo:
#   bash scripts/encrypt-secrets-with-data-key.sh           # shows what would change
#   bash scripts/encrypt-secrets-with-data-key.sh --apply   # moves them
# Needs: aws sso login (my admin role), jq. Values are never printed.
set -euo pipefail

REGION="eu-central-1"
PREFIX="/cdebite"
KEY_ALIAS="alias/cdebite-data"
export AWS_REGION="$REGION"
APPLY=false
[[ "${1:-}" == "--apply" ]] && APPLY=true

command -v jq >/dev/null || { echo "jq is missing: sudo apt install -y jq"; exit 1; }
aws sts get-caller-identity >/dev/null 2>&1 || { echo "No AWS session: run aws sso login"; exit 1; }
key_arn=$(aws kms describe-key --key-id "$KEY_ALIAS" --query KeyMetadata.Arn --output text 2>/dev/null) \
  || { echo "$KEY_ALIAS not found: is infra/aws applied?"; exit 1; }
key_id=${key_arn##*/}

params=$(aws ssm describe-parameters \
  --parameter-filters "Key=Path,Option=Recursive,Values=${PREFIX}" "Key=Type,Values=SecureString" \
  --query 'Parameters[].{Name:Name,KeyId:KeyId,Description:Description,Tier:Tier}' --output json)
total=$(jq length <<<"$params")
echo "SecureString parameters under ${PREFIX}: ${total}"

umask 077
work=$(mktemp -d /dev/shm/cdebite-secrets.XXXXXX)
trap 'rm -rf "$work"' EXIT

moved=0
while read -r p; do
  name=$(jq -r .Name <<<"$p")
  current=$(jq -r .KeyId <<<"$p")
  if [[ "$current" == "$KEY_ALIAS" || "$current" == "$key_arn" || "$current" == "$key_id" ]]; then
    printf "  %-52s already on %s\n" "$name" "$KEY_ALIAS"
    continue
  fi
  if [[ "$APPLY" != "true" ]]; then
    printf "  %-52s %s -> %s (dry run)\n" "$name" "$current" "$KEY_ALIAS"
    continue
  fi

  # Everything needed to recreate the parameter, held in memory only.
  aws ssm get-parameter --name "$name" --with-decryption --query Parameter.Value --output json > "$work/value.json"
  tags=$(aws ssm list-tags-for-resource --resource-type Parameter --resource-id "$name" --query TagList --output json)
  jq -n --arg name "$name" --arg key "$KEY_ALIAS" --slurpfile v "$work/value.json" --argjson p "$p" --argjson tags "$tags" '
    {Name: $name, Value: $v[0], Type: "SecureString", KeyId: $key, Tier: ($p.Tier // "Standard")}
    + (if ($p.Description // "") != "" then {Description: $p.Description} else {} end)
    + (if ($tags | length) > 0 then {Tags: $tags} else {} end)' > "$work/input.json"
  before=$(sha256sum < "$work/value.json")

  aws ssm delete-parameter --name "$name"
  if ! aws ssm put-parameter --cli-input-json "file://$work/input.json" >/dev/null; then
    cp "$work/input.json" "$HOME/cdebite-restore-$(basename "$name").json"
    echo "  FAILED to recreate $name. Restore it with:"
    echo "    aws ssm put-parameter --cli-input-json file://$HOME/cdebite-restore-$(basename "$name").json && rm $HOME/cdebite-restore-$(basename "$name").json"
    exit 1
  fi
  after=$(aws ssm get-parameter --name "$name" --with-decryption --query Parameter.Value --output json | sha256sum)
  if [[ "$before" != "$after" ]]; then
    echo "  $name: value changed during the move. Stopping. Check it in the console."
    exit 1
  fi
  printf "  %-52s moved to %s (value checked)\n" "$name" "$KEY_ALIAS"
  moved=$((moved + 1))
  rm -f "$work/value.json" "$work/input.json"
done < <(jq -c '.[]' <<<"$params")

if [[ "$APPLY" == "true" ]]; then
  echo "Moved ${moved} parameter(s)."
else
  echo "Dry run. Run again with --apply to move them."
fi
