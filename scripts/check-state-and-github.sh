#!/usr/bin/env bash
# CDEBite check: S3 remote state, native locking, and GitHub settings as code.
# Run from anywhere inside the repo:  bash scripts/check-state-and-github.sh
# Needs: aws sso login (profile in AWS_PROFILE), gh auth status green, gcloud ADC for infra/google.
# Read-only, except one deliberate test: an empty commit pushed straight to main, which must be refused.
set -uo pipefail

ok()   { printf "  %-44s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-44s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
FAILED=0
REPO="Tbrown1998/cde_bite"
STACKS=(bootstrap google github)

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }

echo "== Tools and sign-ins"
tfv=$(terraform version -json 2>/dev/null | python3 -c 'import sys,json; print(json.load(sys.stdin)["terraform_version"])' 2>/dev/null)
if [[ -n "$tfv" ]] && printf '1.11.0\n%s\n' "$tfv" | sort -V -C; then ok "terraform >= 1.11" "$tfv"; else fail "terraform >= 1.11" "${tfv:-not found}"; fi
acct=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
[[ -n "$acct" ]] && ok "AWS session" "account $acct" || fail "AWS session" "run: aws sso login"
gh auth status >/dev/null 2>&1 && ok "gh signed in" || fail "gh signed in" "run: gh auth login"

echo "== Files"
for f in infra/backend.hcl infra/bootstrap/main.tf infra/bootstrap/backend.tf infra/github/main.tf \
         infra/github/versions.tf infra/google/versions.tf scripts/check-quality-gates.sh; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done
[[ ! -f infra/github/imports.tf ]] && ok "imports.tf removed after import" || fail "imports.tf removed after import" "delete it once apply has run"
grep -q 'use_lockfile *= *true' infra/backend.hcl 2>/dev/null && ok "backend.hcl: use_lockfile = true" || fail "backend.hcl: use_lockfile = true"
grep -Eq '^[[:space:]]*encrypt' infra/backend.hcl 2>/dev/null && fail "backend.hcl: no encrypt line" "remove it: it would bypass the KMS key" || ok "backend.hcl: no encrypt line"
local_state=$(find infra -name 'terraform.tfstate*' -not -path '*/.terraform/*' 2>/dev/null)
[[ -z "$local_state" ]] && ok "no local state files left" || fail "no local state files left" "$(echo "$local_state" | tr '\n' ' ')"
for s in "${STACKS[@]}"; do
  [[ -n "$(git ls-files "infra/$s/.terraform.lock.hcl")" || -f "infra/$s/.terraform.lock.hcl" ]] \
    && ok "infra/$s/.terraform.lock.hcl" || fail "infra/$s/.terraform.lock.hcl" "run terraform init there"
done

BUCKET=$(sed -nE 's/^[[:space:]]*bucket[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' infra/backend.hcl 2>/dev/null)
KEY_ARN=$(aws kms describe-key --key-id alias/cdebite-tfstate --query KeyMetadata.Arn --output text 2>/dev/null)

echo "== State bucket ${BUCKET:-?}"
[[ -n "$BUCKET" ]] || fail "bucket name in backend.hcl" "not found"
v=$(aws s3api get-bucket-versioning --bucket "$BUCKET" --query Status --output text 2>/dev/null)
[[ "$v" == "Enabled" ]] && ok "versioning" "$v" || fail "versioning" "${v:-unreadable}"
enc=$(aws s3api get-bucket-encryption --bucket "$BUCKET" \
  --query 'ServerSideEncryptionConfiguration.Rules[0].[ApplyServerSideEncryptionByDefault.SSEAlgorithm,ApplyServerSideEncryptionByDefault.KMSMasterKeyID,BucketKeyEnabled]' --output text 2>/dev/null)
read -r alg kid bk <<<"$enc"
[[ "$alg" == "aws:kms" && "$kid" == "$KEY_ARN" && "$bk" == "True" ]] && ok "default encryption = state KMS key" "bucket key on" || fail "default encryption = state KMS key" "${enc:-unreadable}"
rot=$(aws kms get-key-rotation-status --key-id "$KEY_ARN" --query KeyRotationEnabled --output text 2>/dev/null)
[[ "$rot" == "True" ]] && ok "KMS key rotation" || fail "KMS key rotation" "${rot:-unreadable}"
pab=$(aws s3api get-public-access-block --bucket "$BUCKET" \
  --query 'PublicAccessBlockConfiguration.[BlockPublicAcls,IgnorePublicAcls,BlockPublicPolicy,RestrictPublicBuckets]' --output text 2>/dev/null)
[[ "$pab" == $'True\tTrue\tTrue\tTrue' ]] && ok "public access blocked (all 4)" || fail "public access blocked (all 4)" "${pab:-unreadable}"
own=$(aws s3api get-bucket-ownership-controls --bucket "$BUCKET" --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text 2>/dev/null)
[[ "$own" == "BucketOwnerEnforced" ]] && ok "ACLs disabled" "$own" || fail "ACLs disabled" "${own:-unreadable}"
pol=$(aws s3api get-bucket-policy --bucket "$BUCKET" --query Policy --output text 2>/dev/null)
for sid in DenyInsecureTransport DenyNonKmsEncryptionHeader DenyOtherKmsKeys; do
  grep -q "$sid" <<<"$pol" && ok "bucket policy: $sid" || fail "bucket policy: $sid" "missing"
done
lc=$(aws s3api get-bucket-lifecycle-configuration --bucket "$BUCKET" --query 'Rules[0].NoncurrentVersionExpiration.NoncurrentDays' --output text 2>/dev/null)
[[ "$lc" =~ ^[0-9]+$ ]] && ok "lifecycle: old versions expire" "$lc days" || fail "lifecycle: old versions expire" "${lc:-none}"
tag=$(aws s3api get-bucket-tagging --bucket "$BUCKET" --query "TagSet[?Key=='Project'].Value" --output text 2>/dev/null)
[[ "$tag" == "cdebite" ]] && ok "tag Project=cdebite" || fail "tag Project=cdebite" "${tag:-missing}"

echo "== State files (one per folder, encrypted with the state key)"
for s in "${STACKS[@]}"; do
  h=$(aws s3api head-object --bucket "$BUCKET" --key "$s/terraform.tfstate" --query '[ServerSideEncryption,SSEKMSKeyId]' --output text 2>/dev/null)
  read -r sse skid <<<"$h"
  [[ "$sse" == "aws:kms" && "$skid" == "$KEY_ARN" ]] && ok "$s/terraform.tfstate" "aws:kms, state key" || fail "$s/terraform.tfstate" "${h:-missing}"
done
nv=$(aws s3api list-object-versions --bucket "$BUCKET" --prefix github/terraform.tfstate \
  --query "length(Versions[?Key=='github/terraform.tfstate'])" --output text 2>/dev/null)
[[ "${nv:-0}" =~ ^[0-9]+$ && "${nv:-0}" -ge 2 ]] && ok "github state has old versions" "$nv versions" || fail "github state has old versions" "${nv:-0}"

echo "== No drift (terraform plan matches the real world)"
for s in "${STACKS[@]}"; do
  if ! terraform -chdir="infra/$s" init -backend-config=../backend.hcl -input=false >/tmp/state-check-init-"$s".log 2>&1; then
    fail "infra/$s init" "see /tmp/state-check-init-$s.log"; continue
  fi
  terraform -chdir="infra/$s" plan -detailed-exitcode -input=false -lock-timeout=60s >/tmp/state-check-plan-"$s".log 2>&1
  case $? in
    0) ok "infra/$s: no changes" ;;
    2) fail "infra/$s: no changes" "drift, see /tmp/state-check-plan-$s.log" ;;
    *) fail "infra/$s: no changes" "plan error, see /tmp/state-check-plan-$s.log" ;;
  esac
done
locks=$(aws s3api list-objects-v2 --bucket "$BUCKET" --query "Contents[?ends_with(Key, '.tflock')].Key" --output text 2>/dev/null)
[[ -z "$locks" || "$locks" == "None" ]] && ok "no lock files left behind" || fail "no lock files left behind" "$locks"

echo "== GitHub settings (what GitHub reports)"
r=$(gh api "repos/$REPO" --jq '[.visibility,.allow_squash_merge,.allow_merge_commit,.allow_rebase_merge,.delete_branch_on_merge,.allow_update_branch,.default_branch]|@tsv' 2>/dev/null)
[[ "$r" == $'public\ttrue\tfalse\tfalse\ttrue\ttrue\tmain' ]] && ok "repo: public, squash only, tidy branches" || fail "repo: public, squash only, tidy branches" "${r:-unreadable}"
rs=$(gh api "repos/$REPO/rulesets" --jq '.[] | select(.name=="protect-main") | .id' 2>/dev/null)
if [[ -n "$rs" ]]; then
  d=$(gh api "repos/$REPO/rulesets/$rs" --jq '[.enforcement, (.bypass_actors|length), ([.rules[].type]|sort|join(","))]|@tsv' 2>/dev/null)
  read -r enf nby rules <<<"$d"
  [[ "$enf" == "active" ]] && ok "ruleset protect-main active" "id $rs" || fail "ruleset protect-main active" "$enf"
  [[ "$nby" == "0" ]] && ok "ruleset bypass list empty" || fail "ruleset bypass list empty" "$nby actors"
  for t in deletion non_fast_forward pull_request required_linear_history; do
    [[ ",$rules," == *",$t,"* ]] && ok "rule $t" || fail "rule $t" "missing"
  done
else
  fail "ruleset protect-main" "not found"
fi
var=$(gh api "repos/$REPO/actions/variables/DOCKERHUB_USERNAME" --jq .value 2>/dev/null)
[[ -n "$var" ]] && ok "variable DOCKERHUB_USERNAME" "$var" || fail "variable DOCKERHUB_USERNAME" "missing"
gh api "repos/$REPO/actions/secrets/DOCKERHUB_TOKEN" >/dev/null 2>&1 && ok "secret DOCKERHUB_TOKEN exists (manual)" || fail "secret DOCKERHUB_TOKEN exists (manual)" "missing"

echo "== main refuses a direct push (GH013)"
# Builds an empty commit on top of origin/main without touching any local branch, then pushes it.
git fetch -q origin main 2>/dev/null
sha=$(git commit-tree "origin/main^{tree}" -p origin/main -m "ruleset check: this push must be refused" 2>/dev/null)
if [[ -z "$sha" ]]; then
  fail "direct push to main refused" "could not build test commit"
else
  out=$(git push origin "$sha:refs/heads/main" 2>&1); rc=$?
  if [[ $rc -ne 0 && "$out" == *GH013* ]]; then ok "direct push to main refused" "GH013"
  elif [[ $rc -ne 0 ]]; then fail "direct push to main refused" "refused, but not by the ruleset: $out"
  else fail "direct push to main refused" "IT WAS ACCEPTED: fix the ruleset now"
  fi
fi

echo "== Quality gates"
if SKIP=no-commit-to-branch uv run pre-commit run --all-files >/tmp/precommit-state-check.log 2>&1; then
  ok "pre-commit run --all-files"
else
  fail "pre-commit run --all-files" "see /tmp/precommit-state-check.log"
fi

echo
[[ $FAILED -eq 0 ]] && echo "State and GitHub check: ALL OK" || echo "State and GitHub check: some checks FAILED"
exit $FAILED
