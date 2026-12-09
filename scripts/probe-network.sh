#!/usr/bin/env bash
# Network probe: launches one tiny throwaway instance in my private subnet and
# reports what the network lets it do. It proves, with real traffic:
#   - the instance gets no public IP (my subnets never hand one out)
#   - it reaches the internet only through the NAT gateway, from my fixed Elastic IP
#   - it reaches S3 (through the gateway endpoint)
#   - when the runtime is off, it reaches nothing outside AWS
# It also generates traffic, so VPC Flow Logs have something to record.
#
# Run from anywhere inside the repo:  bash scripts/probe-network.sh
# Needs: aws sso login (profile in AWS_PROFILE), jq.
# Cost: a t4g.nano for 3 to 5 minutes, well under 1 cent. The instance has no
# IAM role, no key pair and no inbound rules, and it is terminated at the end
# (also if the script is interrupted).
set -uo pipefail

REGION="eu-central-1"
AMI_PARAM="/aws/service/ami-amazon-linux-latest/al2023-ami-minimal-kernel-default-arm64"
MARKER="CDEBITE_PROBE"
export AWS_REGION="$REGION"

command -v jq >/dev/null || { echo "jq is missing: sudo apt install -y jq"; exit 1; }
aws sts get-caller-identity >/dev/null 2>&1 || { echo "No AWS session: run aws sso login"; exit 1; }

tag() { # tag <resource-type> <Name tag> -> ID of my resource with that Name
  aws ec2 "describe-$1" --filters "Name=tag:Name,Values=$2" "Name=tag:Project,Values=cdebite" \
    --query "$3" --output text 2>/dev/null
}
vpc=$(tag vpcs cdebite-vpc 'Vpcs[0].VpcId')
subnet=$(tag subnets cdebite-private-a 'Subnets[0].SubnetId')
sg=$(tag security-groups cdebite-airflow-host 'SecurityGroups[0].GroupId')
eip=$(tag addresses cdebite-nat-egress 'Addresses[0].PublicIp')
for v in vpc subnet sg eip; do
  [[ -n "${!v}" && "${!v}" != "None" ]] || { echo "Can't find my $v. Is infra/network applied?"; exit 1; }
done
nat=$(aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$vpc" "Name=state,Values=available" \
  --query 'NatGateways[0].NatGatewayId' --output text 2>/dev/null)
[[ "$nat" == "None" || -z "$nat" ]] && nat="" && echo "Runtime is OFF (no NAT gateway): expecting no internet access."
[[ -n "$nat" ]] && echo "Runtime is ON (NAT gateway $nat): expecting egress from $eip."

ami=$(aws ssm get-parameter --name "$AMI_PARAM" --query Parameter.Value --output text)

# The probe writes one line to the serial console, which I can read without logging in.
user_data=$(cat <<EOF
#!/bin/bash
ip=\$(curl -s --max-time 10 https://checkip.amazonaws.com || true)
s3=\$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://s3.${REGION}.amazonaws.com/ || true)
gh=\$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://github.com/ || true)
echo "${MARKER} egress_ip=\${ip:-none} s3_http=\${s3:-000} github_http=\${gh:-000}" | tee /dev/console /dev/ttyS0
sleep 30
poweroff
EOF
)

echo "Launching a t4g.nano probe in $subnet (security group cdebite-airflow-host)..."
iid=$(aws ec2 run-instances --image-id "$ami" --instance-type t4g.nano \
  --subnet-id "$subnet" --security-group-ids "$sg" \
  --metadata-options HttpTokens=required,HttpEndpoint=enabled \
  --instance-initiated-shutdown-behavior terminate \
  --user-data "$user_data" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=cdebite-network-probe},{Key=Project,Value=cdebite},{Key=Environment,Value=shared},{Key=Owner,Value=Tbrown1998},{Key=ManagedBy,Value=manual},{Key=Component,Value=network},{Key=Repo,Value=cde_bite}]" \
  --query 'Instances[0].InstanceId' --output text)
[[ "$iid" == i-* ]] || { echo "Launch failed."; exit 1; }
trap 'aws ec2 terminate-instances --instance-ids "$iid" >/dev/null 2>&1; echo "Probe $iid terminated."' EXIT
echo "Probe $iid launched."

aws ec2 wait instance-running --instance-ids "$iid"
info=$(aws ec2 describe-instances --instance-ids "$iid" --query 'Reservations[0].Instances[0]' --output json)
echo "  private IP: $(jq -r .PrivateIpAddress <<<"$info")"
echo "  public IP:  $(jq -r '.PublicIpAddress // "none"' <<<"$info")"

echo "Waiting for the probe's report on the serial console (up to 6 minutes)..."
line=""
for _ in $(seq 1 36); do
  line=$(aws ec2 get-console-output --instance-id "$iid" --latest --output text --query Output 2>/dev/null \
    | tr -d '\r' | grep -o "${MARKER} egress_ip=[^ ]* s3_http=[0-9]* github_http=[0-9]*" | tail -1)
  [[ -n "$line" ]] && break
  sleep 10
done
[[ -n "$line" ]] || { echo "No report from the probe. Check the instance's console in the EC2 console."; exit 1; }
echo "  report: $line"

got_ip=$(sed -E 's/.*egress_ip=([^ ]*).*/\1/' <<<"$line")
s3=$(sed -E 's/.*s3_http=([0-9]*).*/\1/' <<<"$line")
gh=$(sed -E 's/.*github_http=([0-9]*).*/\1/' <<<"$line")
pub=$(jq -r '.PublicIpAddress // "none"' <<<"$info")

echo
echo "== Result"
rc=0
check() { if [[ "$2" == "yes" ]]; then printf "  %-48s OK    %s\n" "$1" "$3"; else printf "  %-48s FAIL  %s\n" "$1" "$3"; rc=1; fi; }
check "probe has no public IP" "$([[ "$pub" == "none" ]] && echo yes)" "$pub"
# Any HTTP status means the request reached S3; 000 means it never connected.
check "S3 reachable through the gateway endpoint" "$([[ "$s3" != "000" ]] && echo yes)" "HTTP $s3"
if [[ -n "$nat" ]]; then
  check "internet egress from my Elastic IP" "$([[ "$got_ip" == "$eip" ]] && echo yes)" "seen as $got_ip, expected $eip"
  check "github.com reachable" "$([[ "$gh" != "000" ]] && echo yes)" "HTTP $gh"
else
  check "no internet with the runtime off" "$([[ "$got_ip" == "none" && "$gh" == "000" ]] && echo yes)" "egress_ip=$got_ip github=$gh"
fi
echo
echo "Flow log records for this probe reach S3 within about 10 minutes (then: bash scripts/check-network.sh)."
exit $rc
