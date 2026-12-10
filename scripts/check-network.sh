#!/usr/bin/env bash
# CDEBite check: my private network matches its design. No public subnets, no
# inbound path from the internet, egress only through the NAT gateway's fixed
# Elastic IP, S3 through the gateway endpoint, flow logs landing in S3, the runtime
# switch in the state the repo says, and CI allowed to run the switch but not to
# remove the parts that must outlive it.
# Run from anywhere inside the repo:  bash scripts/check-network.sh
# Needs: aws sso login (profile in AWS_PROFILE), jq, terraform, uv.
# Read-only: describe calls, the IAM policy simulator and terraform plan -lock=false.
set -uo pipefail

ok()   { printf "  %-56s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-56s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-56s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
REGION="eu-central-1"
VPC_CIDR="10.20.0.0/16"
NAT_AZ="eu-central-1a"
export AWS_REGION="$REGION"

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }

echo "== Tools and sign-ins"
acct=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
[[ -n "$acct" ]] && ok "AWS session" "account $acct" || { fail "AWS session" "run: aws sso login"; echo "Can't continue without AWS."; exit 1; }
for t in jq terraform uv; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done

echo "== Files"
for f in infra/runtime.json infra/network/main.tf infra/network/nat.tf infra/network/security.tf \
         infra/network/endpoints.tf infra/network/flow_logs.tf infra/network/outputs.tf \
         infra/network/.terraform.lock.hcl scripts/probe-network.sh; do
  [[ -f "$f" ]] && ok "$f" || fail "$f" "missing"
done

echo "== Runtime switch"
want_on=$(jq -r .runtime_enabled infra/runtime.json 2>/dev/null)
[[ "$want_on" == "true" || "$want_on" == "false" ]] && ok "infra/runtime.json" "runtime_enabled = $want_on" || fail "infra/runtime.json" "unreadable"

echo "== VPC and subnets"
vpc_json=$(aws ec2 describe-vpcs --filters "Name=tag:Name,Values=cdebite-vpc" "Name=tag:Project,Values=cdebite" --query 'Vpcs[0]' --output json 2>/dev/null)
vpc=$(jq -r '.VpcId // empty' <<<"$vpc_json")
[[ -n "$vpc" ]] || { fail "VPC cdebite-vpc" "not found: is infra/network applied?"; exit 1; }
cidr=$(jq -r .CidrBlock <<<"$vpc_json")
[[ "$cidr" == "$VPC_CIDR" ]] && ok "VPC cdebite-vpc" "$vpc $cidr" || fail "VPC CIDR" "$cidr"
dns_s=$(aws ec2 describe-vpc-attribute --vpc-id "$vpc" --attribute enableDnsSupport --query EnableDnsSupport.Value --output text)
dns_h=$(aws ec2 describe-vpc-attribute --vpc-id "$vpc" --attribute enableDnsHostnames --query EnableDnsHostnames.Value --output text)
[[ "$dns_s" == "True" && "$dns_h" == "True" ]] && ok "DNS support and hostnames on" || fail "DNS support and hostnames on" "$dns_s/$dns_h"
subnets=$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$vpc" --output json)
n=$(jq '.Subnets | length' <<<"$subnets")
[[ "$n" == "2" ]] && ok "2 subnets" "$(jq -r '[.Subnets[] | "\(.AvailabilityZone) \(.CidrBlock)"] | join(", ")' <<<"$subnets")" || fail "2 subnets" "found $n"
npub=$(jq '[.Subnets[] | select(.MapPublicIpOnLaunch == true)] | length' <<<"$subnets")
[[ "$npub" == "0" ]] && ok "no subnet hands out public IPs" || fail "no subnet hands out public IPs" "$npub do"
igw=$(aws ec2 describe-internet-gateways --filters "Name=attachment.vpc-id,Values=$vpc" --query 'InternetGateways[0].InternetGatewayId' --output text)
[[ "$igw" == igw-* ]] && ok "internet gateway attached" "$igw (used only by the NAT gateway)" || fail "internet gateway attached" "$igw"

echo "== Routes: no public subnets"
rts=$(aws ec2 describe-route-tables --filters "Name=vpc-id,Values=$vpc" --output json)
# A subnet is public if its route table (its own, or the main one) sends traffic to an internet gateway.
public_rts=$(jq -r '[.RouteTables[] | select(any(.Routes[]; (.GatewayId // "") | startswith("igw-")))
  | select(any(.Associations[]?; .SubnetId != null or .Main == true)) | .RouteTableId] | join(" ")' <<<"$rts")
[[ -z "$public_rts" ]] && ok "no subnet or main route table routes to the IGW" || fail "no subnet or main route table routes to the IGW" "$public_rts"
priv_rt=$(jq -r '.RouteTables[] | select(any(.Tags[]?; .Key=="Name" and .Value=="cdebite-private")) | .RouteTableId' <<<"$rts")
nassoc=$(jq --arg rt "$priv_rt" '[.RouteTables[] | select(.RouteTableId==$rt) | .Associations[]? | select(.SubnetId)] | length' <<<"$rts")
[[ "$nassoc" == "2" ]] && ok "both subnets use cdebite-private" "$priv_rt" || fail "both subnets use cdebite-private" "$nassoc associated"
default_route=$(jq -r --arg rt "$priv_rt" '.RouteTables[] | select(.RouteTableId==$rt) | .Routes[] | select(.DestinationCidrBlock=="0.0.0.0/0") | (.NatGatewayId // .GatewayId // "other")' <<<"$rts")

echo "== NAT gateway and Elastic IP"
eip_json=$(aws ec2 describe-addresses --filters "Name=tag:Name,Values=cdebite-nat-egress" --query 'Addresses[0]' --output json)
eip=$(jq -r '.PublicIp // empty' <<<"$eip_json")
eip_alloc=$(jq -r '.AllocationId // empty' <<<"$eip_json")
[[ -n "$eip" ]] && ok "Elastic IP kept (outside the switch)" "$eip" || fail "Elastic IP kept (outside the switch)" "missing"
nats=$(aws ec2 describe-nat-gateways --filter "Name=vpc-id,Values=$vpc" "Name=state,Values=pending,available" --output json)
nnat=$(jq '.NatGateways | length' <<<"$nats")
nat_on=false
if [[ "$want_on" == "true" ]]; then
  if [[ "$nnat" == "1" ]]; then
    nat_on=true
    nat=$(jq -r '.NatGateways[0].NatGatewayId' <<<"$nats")
    ok "1 NAT gateway (runtime on)" "$nat $(jq -r '.NatGateways[0].State' <<<"$nats")"
    mode=$(jq -r '.NatGateways[0].AvailabilityMode // "unknown"' <<<"$nats")
    [[ "$mode" == "regional" ]] && ok "regional mode (no subnet of its own)" || fail "regional mode (no subnet of its own)" "$mode"
    auto=$(jq -r '.NatGateways[0].AutoProvisionZones // "unknown"' <<<"$nats")
    [[ "$auto" == "disabled" ]] && ok "manual mode (AWS adds no AZs or IPs)" "AutoProvisionZones $auto" || fail "manual mode (AWS adds no AZs or IPs)" "AutoProvisionZones $auto"
    addrs=$(jq -r '[.NatGateways[0].NatGatewayAddresses[]? | "\(.AllocationId)@\(.AvailabilityZone // "?")"] | join(" ")' <<<"$nats")
    [[ "$addrs" == "${eip_alloc}@${NAT_AZ}" ]] && ok "only my Elastic IP, only in $NAT_AZ" "$eip" || fail "only my Elastic IP, only in $NAT_AZ" "$addrs"
    [[ "$default_route" == "$nat" ]] && ok "cdebite-private 0.0.0.0/0 -> NAT gateway" || fail "cdebite-private 0.0.0.0/0 -> NAT gateway" "${default_route:-no route}"
  else
    fail "1 NAT gateway (runtime on)" "found $nnat"
  fi
else
  [[ "$nnat" == "0" ]] && ok "no NAT gateway (runtime off)" || fail "no NAT gateway (runtime off)" "found $nnat"
  [[ -z "$default_route" ]] && ok "no 0.0.0.0/0 route (runtime off)" || fail "no 0.0.0.0/0 route (runtime off)" "$default_route"
  assoc=$(jq -r '.AssociationId // "none"' <<<"$eip_json")
  info "Elastic IP idle, still mine" "association $assoc"
fi

echo "== Endpoints"
eps=$(aws ec2 describe-vpc-endpoints --filters "Name=vpc-id,Values=$vpc" --output json)
s3ep=$(jq -r --arg rt "$priv_rt" '.VpcEndpoints[] | select(.VpcEndpointType=="Gateway" and (.ServiceName|endswith(".s3")) and .State=="available" and (.RouteTableIds|index($rt))) | .VpcEndpointId' <<<"$eps")
[[ -n "$s3ep" ]] && ok "S3 gateway endpoint on cdebite-private" "$s3ep (free)" || fail "S3 gateway endpoint on cdebite-private" "missing"
nif=$(jq '[.VpcEndpoints[] | select(.VpcEndpointType=="Interface" and (.State=="available" or .State=="pending"))] | length' <<<"$eps")
info "interface endpoints" "$nif (optional, 0.012 USD/hour each)"

echo "== Security groups: nothing reaches in"
sgs=$(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$vpc" --output json)
sg_id() { jq -r --arg n "$1" '.SecurityGroups[] | select(.GroupName==$n) | .GroupId' <<<"$sgs"; }
default_sg=$(sg_id default); airflow_sg=$(sg_id cdebite-airflow-host); airbyte_sg=$(sg_id cdebite-airbyte-host)
rules=$(aws ec2 describe-security-group-rules --filters "Name=group-id,Values=$(jq -r '[.SecurityGroups[].GroupId] | join(",")' <<<"$sgs")" --output json)
open_in=$(jq -r '[.SecurityGroupRules[] | select(.IsEgress==false and ((.CidrIpv4 // "")=="0.0.0.0/0" or (.CidrIpv6 // "")=="::/0")) | .GroupId] | join(" ")' <<<"$rules")
[[ -z "$open_in" ]] && ok "no inbound rule from 0.0.0.0/0 or ::/0" || fail "no inbound rule from 0.0.0.0/0 or ::/0" "$open_in"
nd=$(jq --arg g "$default_sg" '[.SecurityGroupRules[] | select(.GroupId==$g)] | length' <<<"$rules")
[[ "$nd" == "0" ]] && ok "default security group has no rules" || fail "default security group has no rules" "$nd rules"
na=$(jq --arg g "$airflow_sg" '[.SecurityGroupRules[] | select(.GroupId==$g and .IsEgress==false)] | length' <<<"$rules")
[[ "$na" == "0" ]] && ok "cdebite-airflow-host: no inbound rules" || fail "cdebite-airflow-host: no inbound rules" "$na"
ab_in=$(jq -r --arg g "$airbyte_sg" '[.SecurityGroupRules[] | select(.GroupId==$g and .IsEgress==false) | "\(.IpProtocol)/\(.FromPort)-\(.ToPort) from \(.ReferencedGroupInfo.GroupId // .CidrIpv4 // "?")"] | join(", ")' <<<"$rules")
[[ "$ab_in" == "tcp/8000-8000 from $airflow_sg" ]] && ok "cdebite-airbyte-host: inbound 8000 from Airflow only" || fail "cdebite-airbyte-host: inbound 8000 from Airflow only" "$ab_in"
eg=$(jq -r --arg a "$airflow_sg" --arg b "$airbyte_sg" '[.SecurityGroupRules[] | select((.GroupId==$a or .GroupId==$b) and .IsEgress) | "\(.IpProtocol)/\(.FromPort)"] | sort | unique | join(" ")' <<<"$rules")
[[ "$eg" == "tcp/443 tcp/5432 tcp/8000" ]] && ok "host egress limited to 443, 5432, 8000" || fail "host egress limited to 443, 5432, 8000" "$eg"
pubeni=$(aws ec2 describe-network-interfaces --filters "Name=vpc-id,Values=$vpc" --output json \
  | jq -r '[.NetworkInterfaces[] | select(.InterfaceType != "nat_gateway" and .Association.PublicIp != null) | .NetworkInterfaceId] | join(" ")')
[[ -z "$pubeni" ]] && ok "no network interface with a public IP" || fail "no network interface with a public IP" "$pubeni"

echo "== Flow logs"
fl=$(aws ec2 describe-flow-logs --filter "Name=resource-id,Values=$vpc" --query 'FlowLogs[0]' --output json)
fl_ok=$(jq -r '"\(.FlowLogStatus) \(.LogDestinationType) \(.TrafficType) \(.MaxAggregationInterval) \(.DestinationOptions.FileFormat)"' <<<"$fl")
[[ "$fl_ok" == "ACTIVE s3 ALL 60 parquet" ]] && ok "VPC flow log: all traffic, 1 minute, Parquet in S3" || fail "VPC flow log: all traffic, 1 minute, Parquet in S3" "$fl_ok"
bucket=$(jq -r '.LogDestination' <<<"$fl" | sed -E 's#arn:aws:s3:::([^/]+).*#\1#')
if [[ "$nat_on" == "true" ]]; then
  nfl=$(aws ec2 describe-flow-logs --filter "Name=resource-id,Values=$nat" --query 'FlowLogs[0].FlowLogStatus' --output text)
  [[ "$nfl" == "ACTIVE" ]] && ok "NAT gateway flow log" "$nfl" || fail "NAT gateway flow log" "$nfl"
fi
pab=$(aws s3api get-public-access-block --bucket "$bucket" --query 'PublicAccessBlockConfiguration' --output json 2>/dev/null | jq -r '[.[]] | all')
[[ "$pab" == "true" ]] && ok "bucket $bucket: public access blocked" || fail "bucket: public access blocked" "$pab"
enc=$(aws s3api get-bucket-encryption --bucket "$bucket" --query 'ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault.SSEAlgorithm' --output text 2>/dev/null)
ver=$(aws s3api get-bucket-versioning --bucket "$bucket" --query Status --output text 2>/dev/null)
exp=$(aws s3api get-bucket-lifecycle-configuration --bucket "$bucket" --query 'Rules[0].Expiration.Days' --output text 2>/dev/null)
[[ "$enc" == "AES256" && "$ver" == "Enabled" && "$exp" =~ ^[0-9]+$ ]] && ok "bucket encrypted, versioned, expiring" "$enc, $ver, $exp days" || fail "bucket encrypted, versioned, expiring" "$enc, $ver, $exp"
tls=$(aws s3api get-bucket-policy --bucket "$bucket" --query Policy --output text 2>/dev/null | jq -r '[.Statement[].Sid] | join(",")')
[[ "$tls" == *DenyInsecureTransport* && "$tls" == *AWSLogDeliveryWrite* ]] && ok "bucket policy: log delivery only, TLS only" || fail "bucket policy: log delivery only, TLS only" "$tls"
nobj=$(aws s3api list-objects-v2 --bucket "$bucket" --prefix vpc/AWSLogs/ --max-items 1 --query 'length(Contents || `[]`)' --output text 2>/dev/null | head -1)
[[ "$nobj" =~ ^[1-9] ]] && ok "flow log files are arriving in S3" "vpc/AWSLogs/..." || fail "flow log files are arriving in S3" "none yet: run scripts/probe-network.sh, wait 10 minutes"

echo "== CI wiring"
grep -Eq "APPLY_STACKS: '.*\"network\".*'" .github/workflows/terraform.yml && ok "network in APPLY_STACKS" || fail "network in APPLY_STACKS"
grep -Eq "stack: \[.*network.*\]" .github/workflows/terraform.yml && ok "network in the plan matrix" || fail "network in the plan matrix"
aws iam get-role-policy --role-name cdebite-github-apply --policy-name stack-network >/dev/null 2>&1 \
  && ok "apply role has stack-network" || fail "apply role has stack-network" "apply infra/ci from the laptop"

echo "== What CI may do to the network (IAM policy simulator, boundary included)"
STATE="arn:aws:s3:::$(sed -nE 's/^[[:space:]]*bucket[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' infra/backend.hcl)"
EC2="arn:aws:ec2:${REGION}:${acct}"
# expect <role> <allowed|denied> <action> <resource> <label> [region] [context key=value]
expect() {
  local role=$1 want=$2 action=$3 resource=$4 label=$5 region=${6:-$REGION} tagkv=${7:-}
  local ctx=("ContextKeyName=aws:RequestedRegion,ContextKeyValues=${region},ContextKeyType=string")
  # A bare key (Project=cdebite) is a resource tag; a full key (iam:AWSServiceName=...) is passed as is.
  local key=${tagkv%%=*}
  [[ "$key" != *:* ]] && key="aws:ResourceTag/${key}"
  [[ -n "$tagkv" ]] && ctx+=("ContextKeyName=${key},ContextKeyValues=${tagkv#*=},ContextKeyType=string")
  local got
  got=$(aws iam simulate-principal-policy --policy-source-arn "arn:aws:iam::${acct}:role/${role}" \
    --action-names "$action" --resource-arns "$resource" --context-entries "${ctx[@]}" \
    --query 'EvaluationResults[0].EvalDecision' --output text 2>/dev/null)
  local verb="can"; [[ "$want" == "denied" ]] && verb="can't"
  local name="${role#cdebite-github-}: ${verb} ${label}"
  if [[ "$want" == "allowed" && "$got" == "allowed" ]] || [[ "$want" == "denied" && "$got" == *[Dd]eny* ]]; then
    ok "$name" "$got"
  else
    fail "$name" "${got:-simulator error}"
  fi
}
A=cdebite-github-apply; P=cdebite-github-plan
expect $A allowed s3:PutObject         "${STATE}/network/terraform.tfstate" "write network state"
expect $A allowed ec2:CreateNatGateway "${EC2}:natgateway/*"            "create the NAT gateway (switch on)"
expect $A allowed iam:CreateServiceLinkedRole "arn:aws:iam::${acct}:role/aws-service-role/ec2-nat-gateway.amazonaws.com/AWSServiceRoleForNATGateway" "create the NAT gateway service role" "$REGION" "iam:AWSServiceName=ec2-nat-gateway.amazonaws.com"
expect $A allowed ec2:DeleteNatGateway "${EC2}:natgateway/nat-0example" "delete my NAT gateway (switch off)" "$REGION" "Project=cdebite"
expect $A denied  ec2:DeleteNatGateway "${EC2}:natgateway/nat-0example" "delete someone else's NAT gateway" "$REGION" "Project=other"
expect $A allowed ec2:DeleteRoute      "${EC2}:route-table/rtb-0example" "remove my 0.0.0.0/0 route"     "$REGION" "Project=cdebite"
expect $A denied  ec2:ReleaseAddress   "${EC2}:elastic-ip/eipalloc-0example" "release the Elastic IP"   "$REGION" "Project=cdebite"
expect $A denied  ec2:DeleteVpc        "${EC2}:vpc/vpc-0example"        "delete the VPC"                 "$REGION" "Project=cdebite"
expect $A denied  ec2:DeleteSubnet     "${EC2}:subnet/subnet-0example"  "delete a subnet"                "$REGION" "Project=cdebite"
expect $A denied  ec2:DetachInternetGateway "${EC2}:internet-gateway/igw-0example" "detach the internet gateway" "$REGION" "Project=cdebite"
expect $A allowed ec2:DeleteFlowLogs   "${EC2}:vpc-flow-log/fl-0example" "remove the NAT flow log"       "$REGION" "Name=cdebite-nat-flow-log"
expect $A denied  ec2:DeleteFlowLogs   "${EC2}:vpc-flow-log/fl-0example" "remove the VPC flow log"       "$REGION" "Name=cdebite-vpc-flow-log"
expect $A denied  ec2:RunInstances     "${EC2}:instance/*"              "launch instances"
expect $A denied  ec2:CreateNatGateway "arn:aws:ec2:us-east-1:${acct}:natgateway/*" "build outside Frankfurt" "us-east-1"
expect $A allowed s3:CreateBucket      "arn:aws:s3:::cdebite-flow-logs-example" "create the flow log bucket"
expect $A denied  s3:CreateBucket      "arn:aws:s3:::some-other-bucket" "create other buckets"
expect $A denied  iam:CreateServiceLinkedRole "arn:aws:iam::${acct}:role/aws-service-role/elasticloadbalancing.amazonaws.com/AWSServiceRoleForElasticLoadBalancing" "create other service roles" "$REGION" "iam:AWSServiceName=elasticloadbalancing.amazonaws.com"
expect $A denied  s3:DeleteBucket      "arn:aws:s3:::${bucket}"         "delete the flow log bucket"
expect $P denied  ec2:CreateNatGateway "${EC2}:natgateway/*"            "change the network"

echo "== Terraform matches AWS (no drift)"
for stack in network ci; do
  if ! terraform -chdir="infra/$stack" init -backend-config=../backend.hcl -input=false >/dev/null 2>&1; then
    fail "infra/$stack init"; continue
  fi
  terraform -chdir="infra/$stack" plan -lock=false -detailed-exitcode -input=false >/dev/null 2>&1
  case $? in
    0) ok "infra/$stack: no changes" ;;
    2) fail "infra/$stack: no changes" "plan shows changes: run terraform plan there" ;;
    *) fail "infra/$stack: no changes" "plan failed" ;;
  esac
done
tf_on=$(terraform -chdir=infra/network output -raw runtime_enabled 2>/dev/null)
[[ "$tf_on" == "$want_on" ]] && ok "applied runtime matches infra/runtime.json" "$tf_on" || fail "applied runtime matches infra/runtime.json" "state says ${tf_on:-?}"

echo "== Always-on cost of the network right now (Frankfurt list prices)"
hourly=$(awk -v nat="$([[ "$nat_on" == "true" ]] && echo 1 || echo 0)" -v nif="$nif" 'BEGIN { printf "%.3f", 0.005 + nat*0.052 + nif*0.012 }')
monthly=$(awk -v h="$hourly" 'BEGIN { printf "%.2f", h*730 }')
info "Elastic IP 0.005 + NAT 0.052 x $([[ "$nat_on" == "true" ]] && echo 1 || echo 0) + endpoints 0.012 x $nif" "${hourly} USD/hour, ${monthly} USD/month if left like this"

echo "== Quality gates"
SKIP=no-commit-to-branch uv run pre-commit run --all-files >/dev/null 2>&1 && ok "pre-commit (all hooks, all files)" || fail "pre-commit (all hooks, all files)" "run: uv run pre-commit run --all-files"

echo
if [[ "$FAILED" == "0" ]]; then echo "ALL OK"; else echo "SOME CHECKS FAILED (see FAIL lines)"; exit 1; fi
