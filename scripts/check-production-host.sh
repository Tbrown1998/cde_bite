#!/usr/bin/env bash
# CDEBite check: my pipeline runs in production on the private EC2 host.
#
#   default  (about 2 minutes, read only)
#     - the release in infra/host/terraform.tfvars is in ECR, and the runtime switch is on
#     - the Auto Scaling group: one instance, Spot only, several types, in my private subnet
#       in the data volume's AZ, on the newest launch template version
#     - the launch template: newest AL2023 AMI through SSM, IMDSv2 only, no public IP, the
#       host security group and the host role
#     - the instance: Spot, no public IP, IMDSv2 only, tagged Component=airflow, holds the
#       data volume, and the SSM agent is online
#     - the network around it: no inbound rule on its security group, and its traffic
#       leaves through my NAT gateway's Elastic IP
#     - on the host: the boot service is up, the volume is mounted at /data, all five
#       Compose services are healthy on the release image, Airflow builds prod and signs in
#       as AIRFLOW_HOST with the instance role (no AWS keys anywhere), the DAG is loaded and
#       on schedule, the daily backup timer is set and the Spot interruption watcher runs
#   --run    (default, plus the wait for a run: 10 to 45 minutes)
#     - the newest cdebite_daily run on the host (the one a fresh host starts by itself, or
#       one this check triggers) finishes green, posts its summary to Slack, and is in
#       AUDIT.PIPELINE_RUNS as SUCCESS, built prod with the release image
#
# Run from anywhere inside the repo:  bash scripts/check-production-host.sh [--run]
# Needs: aws sso login as my admin role, jq, uv (for --run). The runtime must be on and the
# host up (bash scripts/airflow-host.sh status).
set -uo pipefail

ok()   { printf "  %-62s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-62s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-62s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
REGION=eu-central-1
GROUP=cdebite-airflow-host
VOLUME_NAME=cdebite-airflow-postgres
DAG=cdebite_daily
RUN_TIMEOUT_MIN=60
MODE=quick
case "${1:-}" in
  "") ;;
  --run) MODE=run ;;
  *) echo "usage: bash scripts/check-production-host.sh [--run]"; exit 2 ;;
esac

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
ROOT=$(pwd)
if [[ -z "${AWS_PROFILE:-}" && -f .env ]]; then
  p=$(sed -n 's/^AWS_PROFILE=//p' .env | tail -1 | tr -d '"'); [[ -n "$p" ]] && export AWS_PROFILE="$p"
fi
export AWS_REGION=$REGION AWS_DEFAULT_REGION=$REGION
HOST=(bash "$ROOT/scripts/airflow-host.sh")
on_host() { "${HOST[@]}" run "$1" 2>/dev/null; }
AF() { "${HOST[@]}" airflow "$@" 2>/dev/null; }

echo "CDEBite production host check: $MODE"
echo "== Tools and sign-ins"
caller=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null)
[[ -n "$caller" ]] && ok "AWS session" "${AWS_PROFILE:-default profile}: ${caller##*/}" \
  || { fail "AWS session" "run: aws sso login"; exit 1; }
command -v jq >/dev/null && ok "jq installed" || { fail "jq installed"; exit 1; }
if command -v session-manager-plugin >/dev/null; then
  ok "Session Manager plugin (for the UI tunnel)" "$(session-manager-plugin --version 2>/dev/null)"
else
  info "Session Manager plugin (for the UI tunnel)" "not installed: tunnel and shell need it"
fi

echo "== Release and runtime switch"
TAG=$(sed -n 's/^image_tag *= *"\([0-9a-f]*\)".*/\1/p' infra/host/terraform.tfvars)
[[ -n "$TAG" ]] && ok "release named in infra/host/terraform.tfvars" "$TAG" \
  || { fail "release named in infra/host/terraform.tfvars" "image_tag is empty"; exit 1; }
digest=$(aws ecr describe-images --repository-name cdebite-airflow --image-ids imageTag="$TAG" \
  --query 'imageDetails[0].imageDigest' --output text 2>/dev/null)
[[ "$digest" == sha256:* ]] && ok "release image in ECR" "cdebite-airflow:$TAG ${digest:0:19}" \
  || fail "release image in ECR" "no cdebite-airflow:$TAG"
[[ "$(jq -r .runtime_enabled infra/runtime.json)" == "true" ]] && ok "runtime switch on (infra/runtime.json)" \
  || { fail "runtime switch on (infra/runtime.json)" "false: the host is off by design"; exit 1; }

echo "== Network (from the network stack's tags)"
subnet=$(aws ec2 describe-subnets --filters Name=tag:Name,Values=cdebite-private-a \
  --query 'Subnets[0].[SubnetId, AvailabilityZone, MapPublicIpOnLaunch]' --output text 2>/dev/null)
read -r SUBNET_ID SUBNET_AZ SUBNET_PUBLIC <<<"$subnet"
[[ "$SUBNET_ID" == subnet-* && "$SUBNET_PUBLIC" == "False" ]] && ok "host subnet cdebite-private-a" "$SUBNET_ID $SUBNET_AZ, no public IPs" \
  || fail "host subnet cdebite-private-a" "$subnet"
SG_ID=$(aws ec2 describe-security-groups --filters Name=group-name,Values=cdebite-airflow-host \
  --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null)
n=$(aws ec2 describe-security-group-rules --filters Name=group-id,Values="$SG_ID" \
  --query 'length(SecurityGroupRules[?IsEgress==`false`])' --output text 2>/dev/null)
[[ "$n" == "0" ]] && ok "host security group has no inbound rule" "$SG_ID" || fail "host security group has no inbound rule" "${n:-?} inbound rules"
EIP=$(aws ec2 describe-addresses --filters Name=tag:Name,Values=cdebite-nat-egress --query 'Addresses[0].PublicIp' --output text 2>/dev/null)
nat=$(aws ec2 describe-nat-gateways --filter Name=tag:Name,Values=cdebite-nat Name=state,Values=available \
  --query 'NatGateways[0].NatGatewayId' --output text 2>/dev/null)
[[ "$nat" == nat-* ]] && ok "NAT gateway up" "$nat, Elastic IP $EIP" || fail "NAT gateway up" "none available"

echo "== Auto Scaling group"
asg=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$GROUP" --query 'AutoScalingGroups[0]' --output json 2>/dev/null)
if [[ -z "$asg" || "$asg" == "null" ]]; then
  fail "group $GROUP exists" "not found: has CI applied infra/host?"; exit 1
fi
read -r mn mx dc <<<"$(jq -r '"\(.MinSize) \(.MaxSize) \(.DesiredCapacity)"' <<<"$asg")"
[[ "$mn $mx $dc" == "1 1 1" ]] && ok "exactly one instance (min, max, desired)" "$mn $mx $dc" || fail "exactly one instance (min, max, desired)" "$mn $mx $dc"
[[ "$(jq -r .VPCZoneIdentifier <<<"$asg")" == "$SUBNET_ID" ]] && ok "launches only in cdebite-private-a" "$SUBNET_AZ, where the volume lives" \
  || fail "launches only in cdebite-private-a" "$(jq -r .VPCZoneIdentifier <<<"$asg")"
dist=$(jq -r '.MixedInstancesPolicy.InstancesDistribution | "\(.OnDemandBaseCapacity) \(.OnDemandPercentageAboveBaseCapacity) \(.SpotAllocationStrategy)"' <<<"$asg")
[[ "$dist" == "0 0 price-capacity-optimized" ]] && ok "Spot only, price-capacity-optimized" || fail "Spot only, price-capacity-optimized" "$dist"
types=$(jq -r '[.MixedInstancesPolicy.LaunchTemplate.Overrides[].InstanceType] | join(", ")' <<<"$asg")
[[ "$types" == *,* ]] && ok "more than one instance type" "$types" || fail "more than one instance type" "$types"
# AWS leaves CapacityRebalance out of the answer when it's off.
[[ "$(jq -r '.CapacityRebalance // false' <<<"$asg")" == "false" ]] && ok "no capacity rebalancing (one volume, one holder)" || fail "no capacity rebalancing (one volume, one holder)"
lt_id=$(jq -r .MixedInstancesPolicy.LaunchTemplate.LaunchTemplateSpecification.LaunchTemplateId <<<"$asg")
lt_ver=$(jq -r .MixedInstancesPolicy.LaunchTemplate.LaunchTemplateSpecification.Version <<<"$asg")
lt=$(aws ec2 describe-launch-template-versions --launch-template-id "$lt_id" --versions '$Latest' \
  --query 'LaunchTemplateVersions[0]' --output json 2>/dev/null)
latest=$(jq -r .VersionNumber <<<"$lt")
[[ "$lt_ver" == "$latest" ]] && ok "uses the newest launch template version" "v$latest" || fail "uses the newest launch template version" "group v$lt_ver, newest v$latest"

echo "== Launch template (v$latest)"
ltd=$(jq '.LaunchTemplateData' <<<"$lt")
[[ "$(jq -r .ImageId <<<"$ltd")" == resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64 ]] \
  && ok "AMI: newest Amazon Linux 2023 arm64 at each launch" || fail "AMI: newest Amazon Linux 2023 arm64 at each launch" "$(jq -r .ImageId <<<"$ltd")"
md=$(jq -r '.MetadataOptions | "\(.HttpTokens) \(.HttpPutResponseHopLimit)"' <<<"$ltd")
[[ "$md" == "required 2" ]] && ok "IMDSv2 only, hop limit 2 (for containers)" || fail "IMDSv2 only, hop limit 2 (for containers)" "$md"
ni=$(jq -r '.NetworkInterfaces[0] | "\(.AssociatePublicIpAddress) \(.Groups | join(","))"' <<<"$ltd")
[[ "$ni" == "false $SG_ID" ]] && ok "no public IP, host security group only" || fail "no public IP, host security group only" "$ni"
[[ "$(jq -r .IamInstanceProfile.Name <<<"$ltd")" == "cdebite-airflow-host" ]] && ok "instance profile cdebite-airflow-host" \
  || fail "instance profile cdebite-airflow-host" "$(jq -r .IamInstanceProfile <<<"$ltd")"
ud=$(jq -r '.UserData // ""' <<<"$ltd" | base64 -d 2>/dev/null)
[[ "$ud" == *"IMAGE="*":$TAG"* ]] && ok "user data names the release" "$TAG" || fail "user data names the release" "$TAG not in user data"
[[ -z "$(grep -iE 'password|secret_key|aws_secret|token' <<<"$ud" | grep -v COMPOSE_SHA256)" ]] && ok "no secrets in user data" \
  || fail "no secrets in user data" "found a secret-looking line"

echo "== Instance"
ID=$(jq -r '[.Instances[] | select(.LifecycleState == "InService")][0].InstanceId // empty' <<<"$asg")
if [[ -z "$ID" ]]; then
  fail "an instance is InService" "$(jq -c '[.Instances[] | {InstanceId, LifecycleState}]' <<<"$asg")"; exit 1
fi
inst=$(aws ec2 describe-instances --instance-ids "$ID" --query 'Reservations[0].Instances[0]' --output json)
ok "instance InService" "$ID $(jq -r '"\(.InstanceType) \(.Placement.AvailabilityZone) up since \(.LaunchTime)"' <<<"$inst")"
[[ "$(jq -r .InstanceLifecycle <<<"$inst")" == "spot" ]] && ok "it's a Spot instance" || fail "it's a Spot instance" "$(jq -r .InstanceLifecycle <<<"$inst")"
[[ "$(jq -r '.PublicIpAddress // "none"' <<<"$inst")" == "none" ]] && ok "no public IP" "private $(jq -r .PrivateIpAddress <<<"$inst")" \
  || fail "no public IP" "$(jq -r .PublicIpAddress <<<"$inst")"
[[ "$(jq -r .MetadataOptions.HttpTokens <<<"$inst")" == "required" ]] && ok "IMDSv2 only" || fail "IMDSv2 only"
[[ "$(jq -r '.Tags[] | select(.Key == "Component") | .Value' <<<"$inst")" == "airflow" ]] && ok "tagged Component=airflow (lets it attach the volume)" \
  || fail "tagged Component=airflow (lets it attach the volume)"
[[ "$(jq -r '.KeyName // "none"' <<<"$inst")" == "none" ]] && ok "no SSH key pair" || fail "no SSH key pair" "$(jq -r .KeyName <<<"$inst")"
vol=$(aws ec2 describe-volumes --filters Name=tag:Name,Values="$VOLUME_NAME" \
  --query 'Volumes[0].[VolumeId, Attachments[0].InstanceId, Attachments[0].State, Encrypted]' --output text 2>/dev/null)
read -r VOL_ID VOL_ON VOL_STATE VOL_ENC <<<"$vol"
[[ "$VOL_ON" == "$ID" && "$VOL_STATE" == "attached" ]] && ok "data volume attached to it" "$VOL_ID, encrypted $VOL_ENC" \
  || fail "data volume attached to it" "$vol"
ping=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$ID" --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null)
[[ "$ping" == "Online" ]] && ok "SSM agent online (how I reach it)" || { fail "SSM agent online (how I reach it)" "${ping:-not registered}"; exit 1; }

echo "== On the host (through SSM Run Command)"
s=$(on_host "systemctl is-active cdebite.service")
if [[ "$s" == active* ]]; then
  ok "boot service cdebite.service" "$s"
else
  # Nothing else on the host can pass until the boot service is done, so I stop here
  # with its last log lines instead of a page of follow-on failures.
  fail "boot service cdebite.service" "${s:-?} (activating = still booting or retrying)"
  on_host "journalctl -u cdebite.service --no-pager -n 8 -o cat" | sed 's/^/      /'
  echo
  echo "STOPPED: the host hasn't finished booting. Full log: bash scripts/airflow-host.sh boot-log"
  exit 1
fi
m=$(on_host "findmnt --noheadings --output SOURCE,FSTYPE /data")
[[ "$m" == *xfs* ]] && ok "data volume mounted at /data" "$m" || fail "data volume mounted at /data" "${m:-not mounted}"
ps=$(on_host "bash /opt/cdebite/scripts/airflow-local.sh compose ps --format json")
healthy=$(jq -rs 'flatten | [.[] | select(.Health == "healthy")] | length' <<<"$ps" 2>/dev/null)
[[ "$healthy" == "5" ]] && ok "Postgres and the four Airflow services healthy" "5 of 5" \
  || fail "Postgres and the four Airflow services healthy" "$(jq -rs 'flatten | map("\(.Service)=\(.Health // .State)") | join(" ")' <<<"$ps" 2>/dev/null)"
img=$(on_host "docker inspect --format '{{.Config.Image}}' cdebite-airflow-scheduler-1")
[[ "$img" == *"/cdebite-airflow:$TAG" ]] && ok "running the release image" "${img##*/}" \
  || fail "running the release image" "${img:-?}: bash scripts/airflow-host.sh roll"
envs=$(on_host "docker exec cdebite-airflow-scheduler-1 env")
for kv in "CDEBITE_IMAGE_VERSION=$TAG" "DBT_TARGET=prod" "SNOWFLAKE_USER=AIRFLOW_HOST" "AIRFLOW__CORE__DAGS_ARE_PAUSED_AT_CREATION=false"; do
  grep -qx "$kv" <<<"$envs" && ok "container setting $kv" || fail "container setting $kv" "$(grep "^${kv%%=*}=" <<<"$envs")"
done
grep -q '^AWS_ACCESS_KEY_ID=' <<<"$envs" && fail "no AWS keys in the containers" "AWS_ACCESS_KEY_ID is set" || ok "no AWS keys in the containers"
arn=$(on_host "docker exec cdebite-airflow-scheduler-1 /opt/pipeline-venv/bin/python -c \"import boto3; print(boto3.client('sts').get_caller_identity()['Arn'])\"")
[[ "$arn" == *":assumed-role/cdebite-airflow-host/$ID"* ]] && ok "containers sign in as the instance role" "${arn#*:assumed-role/}" \
  || fail "containers sign in as the instance role" "${arn:-no credentials}"
ip=$(on_host "curl -fsS --max-time 10 https://checkip.amazonaws.com")
[[ -n "$EIP" && "$ip" == "$EIP" ]] && ok "traffic leaves through my Elastic IP (Snowflake allows only it)" "$ip" \
  || fail "traffic leaves through my Elastic IP (Snowflake allows only it)" "${ip:-no answer}, expected $EIP"
dag=$(AF dags list -o json | jq -r --arg d "$DAG" '.[] | select(.dag_id == $d) | .is_paused')
[[ "$dag" == "False" || "$dag" == "false" ]] && ok "DAG $DAG loaded and on schedule (not paused)" || fail "DAG $DAG loaded and on schedule (not paused)" "paused=${dag:-not loaded}"
errs=$(AF dags list-import-errors -o json | jq 'length' 2>/dev/null)
[[ "$errs" == "0" ]] && ok "no DAG import errors" || fail "no DAG import errors" "${errs:-?}"
t=$(on_host "systemctl is-enabled cdebite-backup.timer && systemctl show cdebite-backup.timer --property NextElapseUSecRealtime --value")
[[ "$t" == enabled* ]] && ok "daily backup timer set" "next $(tail -1 <<<"$t")" || fail "daily backup timer set" "${t:-?}"
w=$(on_host "systemctl is-active cdebite-spot-watch.service")
[[ "$w" == active* ]] && ok "Spot interruption watcher running" || fail "Spot interruption watcher running" "${w:-?}"

if [[ "$MODE" == "run" && "$FAILED" != 0 ]]; then
  echo
  echo "STOPPED before the production run: fix the FAIL lines above first."
  exit 1
fi

if [[ "$MODE" == "run" ]]; then
  echo "== A production run (waits up to $RUN_TIMEOUT_MIN minutes)"
  runs=$(AF dags list-runs "$DAG" -o json)
  RUN_ID=$(jq -r 'sort_by(.start_date // .run_after) | last | .run_id // empty' <<<"$runs")
  state=$(jq -r --arg r "$RUN_ID" '.[] | select(.run_id == $r) | .state' <<<"$runs")
  if [[ -z "$RUN_ID" || "$state" == "failed" ]]; then
    RUN_ID="check__$(date -u +%Y%m%dT%H%M%S)"
    AF dags trigger "$DAG" --run-id "$RUN_ID" >/dev/null && info "no run to follow, so I triggered one" "$RUN_ID"
  else
    info "following the newest run" "$RUN_ID ($state)"
  fi
  for ((i = 0; i < RUN_TIMEOUT_MIN * 2; i++)); do
    state=$(AF dags list-runs "$DAG" -o json | jq -r --arg r "$RUN_ID" '.[] | select(.run_id == $r) | .state')
    [[ "$state" == "success" || "$state" == "failed" ]] && break
    sleep 30
  done
  [[ "$state" == "success" ]] && ok "run is green" "$RUN_ID" || fail "run is green" "${state:-timed out}: open the UI with bash scripts/airflow-host.sh tunnel"
  # Counted on the host: the full task list is too long for one Run Command output.
  counts=$(on_host "bash /opt/cdebite/scripts/airflow-local.sh airflow tasks states-for-dag-run $DAG '$RUN_ID' -o json 2>/dev/null \
    | python3 -c 'import collections, json, sys; c = collections.Counter(t[\"state\"] for t in json.load(sys.stdin)); print(\" \".join(f\"{k}={v}\" for k, v in sorted(c.items(), key=str)))'")
  info "task states" "$counts"
  sent=$(on_host "grep -rl 'Slack alert sent (HTTP 200)' '/data/airflow/logs/dag_id=$DAG/run_id=$RUN_ID/task_id=finish_run' 2>/dev/null | head -1")
  [[ -n "$sent" ]] && ok "run summary posted to Slack" || fail "run summary posted to Slack" "see the finish_run log"
  command -v uv >/dev/null || { fail "uv installed (for the Snowflake check)"; exit 1; }
  eval "$(aws configure export-credentials --format env)"
  set -a; source .env; set +a
  export SNOWFLAKE_USER=LAPTOP_ADMIN DBT_TARGET=prod
  uv run --no-sync python scripts/check_airflow.py production "$RUN_ID" "$TAG" || FAILED=1
fi

echo
if [[ "$FAILED" == 0 ]]; then
  echo "ALL OK"
  echo "Open the UI: bash scripts/airflow-host.sh tunnel, then http://localhost:8080"
  echo "When the demo is done, switch the runtime off (infra/runtime.json false) to stop paying for it."
else
  echo "SOME CHECKS FAILED (see FAIL lines above)"
  exit 1
fi
