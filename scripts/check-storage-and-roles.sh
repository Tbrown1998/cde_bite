#!/usr/bin/env bash
# CDEBite check: my storage, secrets and workload roles match their design.
#   - one data key (alias/cdebite-data), rotating, that only my admin role can disable or delete
#   - landing and ops buckets: my key by default, versioned, private, TLS only,
#     the host role only through my VPC endpoint, landing append-only
#   - the ECR repository: immutable tags, scan on push, lifecycle rules
#   - the Airflow data volume: gp3, encrypted with my key, in the host's AZ
#   - every secret under /cdebite on my key, none left on aws/ssm
#   - each role can do its job and is refused what it shouldn't do (IAM policy simulator)
#   - CI can build all of this but can't delete it, and can't become a workload role
# Run from anywhere inside the repo:  bash scripts/check-storage-and-roles.sh
# Needs: aws sso login (profile in AWS_PROFILE), jq, terraform, uv.
# Read-only, except one tiny test file written to and removed from the ops bucket.
set -uo pipefail

ok()   { printf "  %-60s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-60s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-60s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
SKIPPED=0
REGION="eu-central-1"
HOST_AZ="eu-central-1a"
KEY_ALIAS="alias/cdebite-data"
ROLE_PATH="/cdebite/"
GP3_PRICE=0.0952 # USD per GB-month, Frankfurt
export AWS_REGION="$REGION"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }

echo "== Tools and sign-ins"
acct=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
[[ -n "$acct" ]] && ok "AWS session" "account $acct" || { fail "AWS session" "run: aws sso login"; echo "Can't continue without AWS."; exit 1; }
for t in jq terraform uv; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done

echo "== Files"
for f in infra/storage/kms.tf infra/storage/buckets.tf infra/storage/modules/private_bucket/main.tf \
         infra/storage/ecr.tf infra/storage/volumes.tf infra/storage/.terraform.lock.hcl \
         scripts/encrypt-secrets-with-data-key.sh; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done
if [[ -d infra/iam ]]; then
  for f in infra/iam/main.tf infra/iam/hosts.tf infra/iam/snowflake.tf infra/iam/.terraform.lock.hcl; do
    [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
  done
else
  info "infra/iam" "not in this checkout yet"
fi

echo "== Data key"
key=$(aws kms describe-key --key-id "$KEY_ALIAS" --query KeyMetadata --output json 2>/dev/null)
key_arn=$(jq -r '.Arn // empty' <<<"$key")
[[ -n "$key_arn" ]] || { fail "$KEY_ALIAS" "not found: is infra/storage applied?"; exit 1; }
k=$(jq -r '"\(.KeyManager) \(.KeyState) \(.KeySpec) \(.KeyUsage)"' <<<"$key")
[[ "$k" == "CUSTOMER Enabled SYMMETRIC_DEFAULT ENCRYPT_DECRYPT" ]] && ok "$KEY_ALIAS: customer managed, enabled" "${key_arn##*/}" || fail "$KEY_ALIAS: customer managed, enabled" "$k"
rot=$(aws kms get-key-rotation-status --key-id "$key_arn" --output json 2>/dev/null)
[[ "$(jq -r .KeyRotationEnabled <<<"$rot")" == "true" ]] && ok "automatic rotation on" "every $(jq -r '.RotationPeriodInDays // "?"' <<<"$rot") days" || fail "automatic rotation on"
kpol=$(aws kms get-key-policy --key-id "$key_arn" --policy-name default --query Policy --output text 2>/dev/null)
jq -e '.Statement[] | select(.Sid=="OnlyAdminCanDisableOrDelete" and .Effect=="Deny")' <<<"$kpol" >/dev/null \
  && ok "key policy: only my admin role can disable or delete it" || fail "key policy: only my admin role can disable or delete it"
ktag=$(aws kms list-resource-tags --key-id "$key_arn" --query 'Tags[?TagKey==`Project`].TagValue' --output text 2>/dev/null)
[[ "$ktag" == "cdebite" ]] && ok "key tagged Project=cdebite" || fail "key tagged Project=cdebite" "$ktag"

echo "== Buckets"
tfout() { terraform -chdir="infra/$1" output -raw "$2" 2>/dev/null; }
terraform -chdir=infra/storage init -backend-config=../backend.hcl -input=false >/dev/null 2>&1 || fail "infra/storage init"
landing=$(tfout storage landing_bucket)
ops=$(tfout storage ops_bucket)
[[ -n "$landing" && -n "$ops" ]] && ok "buckets from infra/storage outputs" "$landing, $ops" || { fail "buckets from infra/storage outputs"; exit 1; }
vpce=$(aws ec2 describe-vpc-endpoints --filters "Name=tag:Name,Values=cdebite-s3-gateway" --query 'VpcEndpoints[0].VpcEndpointId' --output text 2>/dev/null)
for b in "$landing" "$ops"; do
  short=${b%-*}
  pab=$(aws s3api get-public-access-block --bucket "$b" --query PublicAccessBlockConfiguration --output json 2>/dev/null | jq -r '[.[]] | all')
  own=$(aws s3api get-bucket-ownership-controls --bucket "$b" --query 'OwnershipControls.Rules[0].ObjectOwnership' --output text 2>/dev/null)
  [[ "$pab" == "true" && "$own" == "BucketOwnerEnforced" ]] && ok "$short: public access blocked, ACLs off" || fail "$short: public access blocked, ACLs off" "$pab $own"
  ver=$(aws s3api get-bucket-versioning --bucket "$b" --query Status --output text 2>/dev/null)
  [[ "$ver" == "Enabled" ]] && ok "$short: versioning on" || fail "$short: versioning on" "$ver"
  enc=$(aws s3api get-bucket-encryption --bucket "$b" --query 'ServerSideEncryptionConfiguration.Rules[0]' --output json 2>/dev/null)
  e=$(jq -r '"\(.ApplyServerSideEncryptionByDefault.SSEAlgorithm) \(.ApplyServerSideEncryptionByDefault.KMSMasterKeyID) \(.BucketKeyEnabled)"' <<<"$enc")
  [[ "$e" == "aws:kms $key_arn true" ]] && ok "$short: default encryption is my data key, bucket key on" || fail "$short: default encryption is my data key, bucket key on" "$e"
  sids=$(aws s3api get-bucket-policy --bucket "$b" --query Policy --output text 2>/dev/null | jq -r '[.Statement[].Sid] | sort | join(",")')
  for sid in DenyInsecureTransport DenyNonKmsEncryptionHeader DenyOtherKmsKeys HostsOnlyThroughMyVpcEndpoint OnlyAdminRemovesHistory; do
    [[ ",$sids," == *",$sid,"* ]] || { fail "$short: bucket policy $sid" "missing"; continue; }
  done
  [[ ",$sids," == *",HostsOnlyThroughMyVpcEndpoint,"* ]] && ok "$short: policy TLS only, my key only, hosts via VPC, history admin-only"
  vp=$(aws s3api get-bucket-policy --bucket "$b" --query Policy --output text 2>/dev/null \
    | jq -r '.Statement[] | select(.Sid=="HostsOnlyThroughMyVpcEndpoint") | .Condition.StringNotEquals["aws:SourceVpce"] | if type=="array" then .[0] else . end')
  [[ "$vp" == "$vpce" ]] && ok "$short: hosts only through endpoint $vpce" || fail "$short: hosts only through my S3 endpoint" "policy has ${vp:-none}, VPC has $vpce"
done
lsids=$(aws s3api get-bucket-policy --bucket "$landing" --query Policy --output text | jq -r '[.Statement[].Sid] | join(",")')
[[ ",$lsids," == *",AppendOnly,"* ]] && ok "landing: append-only (DeleteObject refused except admin)" || fail "landing: append-only" "no AppendOnly statement"
lexp=$(aws s3api get-bucket-lifecycle-configuration --bucket "$landing" --query 'Rules[0]' --output json 2>/dev/null)
[[ "$(jq -r '.Expiration.Days // "none"' <<<"$lexp")" == "none" ]] && ok "landing: current files never expire" "old versions after $(jq -r .NoncurrentVersionExpiration.NoncurrentDays <<<"$lexp") days" || fail "landing: current files never expire" "$(jq -c .Expiration <<<"$lexp")"
oexp=$(aws s3api get-bucket-lifecycle-configuration --bucket "$ops" --query 'Rules[0].Expiration.Days' --output text 2>/dev/null)
[[ "$oexp" =~ ^[0-9]+$ ]] && ok "ops: backups and logs expire" "$oexp days" || fail "ops: backups and logs expire" "$oexp"

echo "== Live test: uploads are encrypted with my key, other encryption is refused"
probe="checks/storage-check-$(date +%s).txt"
body=$(mktemp); printf 'storage check\n' > "$body"; trap 'rm -f "$body"' EXIT
if put=$(aws s3api put-object --bucket "$ops" --key "$probe" --body "$body" --output json 2>&1); then
  got=$(jq -r '"\(.ServerSideEncryption) \(.SSEKMSKeyId)"' <<<"$put")
  [[ "$got" == "aws:kms $key_arn" ]] && ok "upload with no header gets my data key" || fail "upload with no header gets my data key" "$got"
  # Clean up: as admin I may remove every version of the test file.
  for v in $(aws s3api list-object-versions --bucket "$ops" --prefix "$probe" --query '[Versions[].VersionId, DeleteMarkers[].VersionId][]' --output text 2>/dev/null); do
    [[ "$v" == "None" ]] || aws s3api delete-object --bucket "$ops" --key "$probe" --version-id "$v" >/dev/null 2>&1
  done
  left=$(aws s3api list-object-versions --bucket "$ops" --prefix "$probe" --query 'length([Versions[], DeleteMarkers[]][])' --output text 2>/dev/null)
  [[ "$left" == "0" ]] && ok "my admin role can remove the test file's history" || fail "my admin role can remove the test file's history" "$left versions left"
else
  fail "upload to ops" "$put"
fi
deny=$(aws s3api put-object --bucket "$landing" --key "checks/aes256-$(date +%s).txt" --body "$body" --server-side-encryption AES256 2>&1)
[[ "$deny" == *AccessDenied* ]] && ok "upload asking for AES256 is refused (landing)" "AccessDenied, nothing written" || fail "upload asking for AES256 is refused (landing)" "$deny"

echo "== Image repository"
repo=$(aws ecr describe-repositories --repository-names cdebite-airflow --query 'repositories[0]' --output json 2>/dev/null)
if [[ -n "$repo" ]]; then
  r=$(jq -r '"\(.imageTagMutability) \(.imageScanningConfiguration.scanOnPush) \(.encryptionConfiguration.encryptionType)"' <<<"$repo")
  [[ "$r" == "IMMUTABLE true AES256" ]] && ok "cdebite-airflow: immutable tags, scan on push" "$(jq -r .repositoryUri <<<"$repo")" || fail "cdebite-airflow: immutable tags, scan on push" "$r"
  nrules=$(aws ecr get-lifecycle-policy --repository-name cdebite-airflow --query lifecyclePolicyText --output text 2>/dev/null | jq '.rules | length')
  [[ "$nrules" == "2" ]] && ok "lifecycle: untagged after 1 day, keep 20 newest" || fail "lifecycle rules" "${nrules:-none}"
else
  fail "ECR repository cdebite-airflow" "missing"
fi

echo "== Data volume (outside the runtime switch)"
total_gb=0
VOLUMES=("cdebite-airflow-postgres airflow 10")
for v in "${VOLUMES[@]}"; do
  read -r name comp size <<<"$v"
  vol=$(aws ec2 describe-volumes --filters "Name=tag:Name,Values=$name" "Name=tag:Project,Values=cdebite" --query 'Volumes' --output json 2>/dev/null)
  n=$(jq length <<<"$vol")
  [[ "$n" == "1" ]] || { fail "$name" "found $n volumes"; continue; }
  d=$(jq -r '.[0] | "\(.VolumeType) \(.Size) \(.Encrypted) \(.KmsKeyId) \(.AvailabilityZone)"' <<<"$vol")
  [[ "$d" == "gp3 $size true $key_arn $HOST_AZ" ]] && ok "$name: gp3 ${size} GiB, my key, $HOST_AZ" "$(jq -r '.[0] | "\(.VolumeId) \(.State)"' <<<"$vol")" || fail "$name" "$d"
  c=$(jq -r '.[0].Tags[] | select(.Key=="Component") | .Value' <<<"$vol")
  [[ "$c" == "$comp" ]] && ok "$name: tagged Component=$comp (attach rule)" || fail "$name: tagged Component=$comp" "$c"
  total_gb=$((total_gb + $(jq -r '.[0].Size' <<<"$vol")))
done

echo "== Secrets on my key"
params=$(aws ssm describe-parameters --parameter-filters "Key=Path,Option=Recursive,Values=/cdebite" --query 'Parameters[].{N:Name,T:Type,K:KeyId}' --output json 2>/dev/null)
for p in /cdebite/shared/slack/alerts_webhook_url /cdebite/shared/supabase/credentials /cdebite/shared/google/sheets_sa_key \
         /cdebite/shared/bootcamp/aws_access_key_id /cdebite/shared/bootcamp/aws_secret_access_key; do
  r=$(jq -r --arg n "$p" '.[] | select(.N==$n) | "\(.T) \(.K)"' <<<"$params")
  [[ "$r" == "SecureString $KEY_ALIAS" ]] && ok "${p#/cdebite/shared/}" "SecureString, $KEY_ALIAS" || fail "${p#/cdebite/shared/}" "${r:-missing} (run scripts/encrypt-secrets-with-data-key.sh --apply)"
done
old=$(jq -r --arg k "$KEY_ALIAS" '[.[] | select(.T=="SecureString" and .K!=$k) | .N] | join(" ")' <<<"$params")
[[ -z "$old" ]] && ok "no secret under /cdebite left on another key" || fail "no secret under /cdebite left on another key" "$old"

echo "== Workload roles"
boundary="arn:aws:iam::${acct}:policy/cdebite-workload-boundary"
aws iam get-policy --policy-arn "$boundary" >/dev/null 2>&1 && ok "cdebite-workload-boundary exists" || fail "cdebite-workload-boundary exists" "apply infra/ci from the laptop"
ROLES_OK=1
for r in cdebite-airflow-host cdebite-snowflake-landing; do
  role=$(aws iam get-role --role-name "$r" --query Role --output json 2>/dev/null)
  if [[ -z "$role" ]]; then
    info "$r" "not there yet (infra/iam not applied)"; ROLES_OK=0; SKIPPED=1; continue
  fi
  d=$(jq -r '"\(.Path) \(.PermissionsBoundary.PermissionsBoundaryArn // "none")"' <<<"$role")
  [[ "$d" == "$ROLE_PATH $boundary" ]] && ok "$r: path $ROLE_PATH, workload boundary" || fail "$r: path $ROLE_PATH, workload boundary" "$d"
done
if [[ "$ROLES_OK" == "1" ]]; then
  r=cdebite-airflow-host
  prof=$(aws iam get-instance-profile --instance-profile-name "$r" --query 'InstanceProfile.Roles[0].RoleName' --output text 2>/dev/null)
  [[ "$prof" == "$r" ]] && ok "instance profile $r" || fail "instance profile $r" "${prof:-missing}"
  trust=$(aws iam get-role --role-name "$r" --query 'Role.AssumeRolePolicyDocument.Statement[0].Principal.Service' --output text)
  [[ "$trust" == "ec2.amazonaws.com" ]] && ok "$r: only EC2 can assume it" || fail "$r: only EC2 can assume it" "$trust"
  managed=$(for r in cdebite-airflow-host cdebite-snowflake-landing; do aws iam list-attached-role-policies --role-name "$r" --query 'AttachedPolicies[].PolicyName' --output text; done | tr -s '\t\n ' ' ' | xargs)
  [[ -z "$managed" ]] && ok "no AWS managed policies (no GetParameter on *)" || fail "no AWS managed policies" "$managed"
fi

echo "== What each role may do (IAM policy simulator, boundary included)"
LANDING="arn:aws:s3:::${landing}"; OPS="arn:aws:s3:::${ops}"
SSM="arn:aws:ssm:${REGION}:${acct}:parameter/cdebite/shared"
EC2="arn:aws:ec2:${REGION}:${acct}"
STATE="arn:aws:s3:::$(sed -nE 's/^[[:space:]]*bucket[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' infra/backend.hcl)"
landing_policy=$(aws s3api get-bucket-policy --bucket "$landing" --query Policy --output text 2>/dev/null)
# expect <role-name> <allowed|denied> <action> <resource> <label> [key=value[:type] ...]
# Set RP=landing to also evaluate the landing bucket policy.
expect() {
  local role=$1 want=$2 action=$3 resource=$4 label=$5; shift 5
  local path="${ROLE_PATH}"; [[ "$role" == cdebite-github-* ]] && path="/"
  local role_arn="arn:aws:iam::${acct}:role${path}${role}"
  local ctx=("ContextKeyName=aws:RequestedRegion,ContextKeyValues=${REGION},ContextKeyType=string"
             "ContextKeyName=aws:PrincipalArn,ContextKeyValues=${role_arn},ContextKeyType=string")
  local kv key val type
  for kv in "$@"; do
    key=${kv%%=*}; val=${kv#*=}; type=string
    [[ "$val" == *:boolean ]] && { type=boolean; val=${val%:boolean}; }
    ctx+=("ContextKeyName=${key},ContextKeyValues=${val},ContextKeyType=${type}")
  done
  local extra=()
  [[ "${RP:-}" == "landing" ]] && extra=(--resource-policy "$landing_policy" --resource-owner "arn:aws:iam::${acct}:root")
  local got
  got=$(aws iam simulate-principal-policy --policy-source-arn "$role_arn" \
    --action-names "$action" --resource-arns "$resource" --context-entries "${ctx[@]}" "${extra[@]}" \
    --query 'EvaluationResults[0].EvalDecision' --output text 2>/dev/null)
  local verb="can"; [[ "$want" == "denied" ]] && verb="can't"
  local name="${role#cdebite-}: ${verb} ${label}"
  name=${name/github-/ci }
  if [[ "$want" == "allowed" && "$got" == "allowed" ]] || [[ "$want" == "denied" && "$got" == *[Dd]eny* ]]; then
    ok "$name" "$got"
  else
    fail "$name" "${got:-simulator error}"
  fi
}
VIA_SSM="kms:ViaService=ssm.${REGION}.amazonaws.com"
VIA_S3="kms:ViaService=s3.${REGION}.amazonaws.com"
VIA_EC2="kms:ViaService=ec2.${REGION}.amazonaws.com"
if [[ "$ROLES_OK" == "1" ]]; then
  AF=cdebite-airflow-host; SF=cdebite-snowflake-landing
  # Airflow host: dlt extracts land here, so it may add and read files but never delete them
  expect $AF allowed s3:PutObject    "${LANDING}/supabase/orders/x.parquet" "add a landing file"
  RP=landing expect $AF allowed s3:PutObject "${LANDING}/supabase/orders/x.parquet" "add a landing file through my VPC endpoint" "aws:SourceVpce=${vpce}"
  RP=landing expect $AF denied  s3:PutObject "${LANDING}/supabase/orders/x.parquet" "add a landing file from outside my VPC" "aws:SourceVpce=vpce-0outside"
  expect $AF allowed s3:GetObject    "${LANDING}/supabase/orders/x.parquet" "read a landing file (dlt state)"
  expect $AF allowed s3:ListBucket   "$LANDING" "list landing files"
  expect $AF denied  s3:DeleteObject "${LANDING}/supabase/orders/x.parquet" "delete a landing file"
  RP=landing expect $AF denied s3:DeleteObject "${LANDING}/supabase/orders/x.parquet" "delete a landing file (bucket policy too)" "aws:SourceVpce=${vpce}"
  expect $AF denied  s3:DeleteObjectVersion "${LANDING}/supabase/orders/x.parquet" "delete a landing file version"
  expect $AF allowed kms:GenerateDataKey "$key_arn" "encrypt landing files with my key" "$VIA_S3" "kms:EncryptionContext:aws:s3:arn=${LANDING}"
  expect $AF allowed s3:PutObject    "${OPS}/airflow/postgres/x.dump" "write its Postgres backup"
  expect $AF denied  s3:PutObject    "${OPS}/other/x.dump" "write outside its ops prefix"
  expect $AF allowed ecr:BatchGetImage "arn:aws:ecr:${REGION}:${acct}:repository/cdebite-airflow" "pull the Airflow image"
  for sec in slack/alerts_webhook_url supabase/credentials google/sheets_sa_key bootcamp/aws_access_key_id bootcamp/aws_secret_access_key; do
    expect $AF allowed ssm:GetParameter "${SSM}/${sec}" "read ${sec}"
  done
  expect $AF allowed kms:Decrypt "$key_arn" "decrypt the Supabase secret" "$VIA_SSM" "kms:EncryptionContext:PARAMETER_ARN=${SSM}/supabase/credentials"
  expect $AF denied  ssm:GetParameter "${SSM}/other/secret" "read a secret not on its list"
  expect $AF denied  kms:Decrypt "$key_arn" "decrypt a secret not on its list" "$VIA_SSM" "kms:EncryptionContext:PARAMETER_ARN=${SSM}/other/secret"
  expect $AF denied  ssm:GetParameterHistory "${SSM}/slack/alerts_webhook_url" "read secret history"
  expect $AF allowed ec2:AttachVolume "${EC2}:volume/vol-0example" "attach its own volume" "aws:ResourceTag/Component=airflow"
  expect $AF denied  ec2:AttachVolume "${EC2}:volume/vol-0example" "attach a volume of another component" "aws:ResourceTag/Component=network"
  expect $AF allowed kms:CreateGrant "$key_arn" "let EC2 use my key for its volume" "$VIA_EC2" "kms:GrantIsForAWSResource=true:boolean"
  expect $AF denied  iam:CreateRole  "arn:aws:iam::${acct}:role/x" "create IAM roles"
  # Snowflake
  expect $SF allowed s3:GetObject    "${LANDING}/supabase/orders/x.parquet" "read landing files"
  expect $SF denied  s3:PutObject    "${LANDING}/supabase/orders/x.parquet" "write landing files"
  expect $SF denied  s3:DeleteObject "${LANDING}/supabase/orders/x.parquet" "delete landing files (no PURGE)"
  expect $SF denied  s3:GetObject    "${OPS}/airflow/postgres/x.dump" "read the ops bucket"
  expect $SF allowed kms:Decrypt "$key_arn" "decrypt landing files" "$VIA_S3" "kms:EncryptionContext:aws:s3:arn=${LANDING}"
  expect $SF denied  kms:Decrypt "$key_arn" "decrypt ops files" "$VIA_S3" "kms:EncryptionContext:aws:s3:arn=${OPS}"
  expect $SF denied  kms:Decrypt "$key_arn" "decrypt secrets" "$VIA_SSM" "kms:EncryptionContext:PARAMETER_ARN=${SSM}/supabase/credentials"
else
  info "role checks" "skipped until infra/iam is applied"
fi

echo "== What CI may do to storage and roles"
A=cdebite-github-apply; P=cdebite-github-plan
expect $A allowed s3:PutObject       "${STATE}/storage/terraform.tfstate" "write storage state"
expect $A allowed s3:PutObject       "${STATE}/iam/terraform.tfstate" "write iam state"
expect $A allowed kms:CreateKey      "*" "create a tagged KMS key" "aws:RequestTag/Project=cdebite"
expect $A denied  kms:CreateKey      "*" "create an untagged KMS key"
expect $A denied  kms:ScheduleKeyDeletion "$key_arn" "schedule deletion of the data key" "aws:ResourceTag/Project=cdebite"
expect $A denied  kms:DisableKey     "$key_arn" "disable the data key" "aws:ResourceTag/Project=cdebite"
expect $A allowed ec2:CreateVolume   "${EC2}:volume/*" "create a tagged volume" "aws:RequestTag/Project=cdebite"
expect $A denied  ec2:DeleteVolume   "${EC2}:volume/vol-0example" "delete a data volume" "aws:ResourceTag/Project=cdebite"
expect $A allowed s3:CreateBucket    "arn:aws:s3:::cdebite-landing-example" "create the landing bucket"
expect $A denied  s3:DeleteBucket    "$LANDING" "delete the landing bucket"
expect $A denied  s3:DeleteObjectVersion "${LANDING}/x" "delete landing history"
expect $A denied  ecr:DeleteRepository "arn:aws:ecr:${REGION}:${acct}:repository/cdebite-airflow" "delete the image repository"
expect $A allowed iam:CreateRole     "arn:aws:iam::${acct}:role/cdebite/cdebite-example" "create a workload role with the boundary" "iam:PermissionsBoundary=${boundary}"
expect $A denied  iam:CreateRole     "arn:aws:iam::${acct}:role/cdebite/cdebite-example" "create a workload role without the boundary"
expect $A denied  iam:CreateRole     "arn:aws:iam::${acct}:role/cdebite-example" "create a role outside /cdebite/" "iam:PermissionsBoundary=${boundary}"
expect $A denied  iam:DeleteRolePermissionsBoundary "arn:aws:iam::${acct}:role/cdebite/cdebite-airflow-host" "remove a workload boundary"
expect $A denied  sts:AssumeRole     "arn:aws:iam::${acct}:role/cdebite/cdebite-airflow-host" "assume a workload role"
expect $A allowed iam:PassRole       "arn:aws:iam::${acct}:role/cdebite/cdebite-airflow-host" "pass a host role to EC2" "iam:PassedToService=ec2.amazonaws.com"
expect $A denied  iam:CreatePolicyVersion "$boundary" "edit the workload boundary"
expect $P denied  ec2:CreateVolume   "${EC2}:volume/*" "create volumes" "aws:RequestTag/Project=cdebite"
expect $P denied  ssm:GetParameter   "${SSM}/supabase/credentials" "read secrets"

echo "== CI wiring"
stacks="storage iam"; [[ "$ROLES_OK" == "0" ]] && stacks="storage"
for s in $stacks; do
  grep -Eq "APPLY_STACKS: '.*\"$s\".*'" .github/workflows/terraform.yml && ok "$s in APPLY_STACKS" || fail "$s in APPLY_STACKS"
  grep -Eq "stack: \[.*\b$s\b.*\]" .github/workflows/terraform.yml && ok "$s in the plan matrix" || fail "$s in the plan matrix"
  aws iam get-role-policy --role-name cdebite-github-apply --policy-name "stack-$s" >/dev/null 2>&1 \
    && ok "apply role has stack-$s" || fail "apply role has stack-$s" "apply infra/ci from the laptop"
done
order=$(sed -nE "s/^[[:space:]]*APPLY_STACKS: '(.*)'/\1/p" .github/workflows/terraform.yml | jq -r 'join(" ")')
want_order="account network storage iam"; [[ "$ROLES_OK" == "0" ]] && want_order="account network storage"
[[ "$order" == "$want_order" || "$order" == "$want_order "* ]] && ok "apply order starts: ${want_order// /, }" || fail "apply order" "$order"

echo "== Terraform matches AWS (no drift)"
for stack in storage iam ci; do
  if ! terraform -chdir="infra/$stack" init -backend-config=../backend.hcl -input=false >/dev/null 2>&1; then
    if [[ "$stack" == "iam" && "$ROLES_OK" == "0" ]]; then info "infra/iam" "not applied yet"; continue; fi
    fail "infra/$stack init"; continue
  fi
  terraform -chdir="infra/$stack" plan -lock=false -detailed-exitcode -input=false >/dev/null 2>&1
  case $? in
    0) ok "infra/$stack: no changes" ;;
    2) [[ "$stack" == "iam" && "$ROLES_OK" == "0" ]] && info "infra/iam: not applied yet" || fail "infra/$stack: no changes" "plan shows changes: run terraform plan there" ;;
    *) fail "infra/$stack: no changes" "plan failed" ;;
  esac
done

echo "== Always-on cost of storage (Frankfurt list prices)"
img_gb=$(aws ecr describe-images --repository-name cdebite-airflow --query 'sum(imageDetails[].imageSizeInBytes)' --output text 2>/dev/null | awk '{ printf "%.2f", ($1=="None"?0:$1)/1e9 }')
s3_gb=0
for b in "$landing" "$ops"; do
  bytes=$(aws s3api list-object-versions --bucket "$b" --query 'sum(Versions[].Size)' --output text 2>/dev/null)
  s3_gb=$(awk -v a="$s3_gb" -v b="${bytes/None/0}" 'BEGIN { printf "%.3f", a + b/1e9 }')
done
monthly=$(awk -v v="$total_gb" -v p="$GP3_PRICE" -v e="$img_gb" -v s="$s3_gb" 'BEGIN { printf "%.2f", 1 + v*p + e*0.10 + s*0.0245 }')
info "KMS key 1.00 + ${total_gb} GiB gp3 x ${GP3_PRICE} + ECR ${img_gb} GB + S3 ${s3_gb} GB" "about ${monthly} USD/month, runtime on or off"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run pre-commit run --all-files >/tmp/precommit-storage-check.log 2>&1 \
  && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "see /tmp/precommit-storage-check.log"

echo
if [[ "$FAILED" != "0" ]]; then echo "SOME CHECKS FAILED (see FAIL lines)"; exit 1; fi
if [[ "$SKIPPED" != "0" ]]; then echo "STORAGE OK (role checks skipped until infra/iam is applied)"; exit 0; fi
echo "ALL OK"
