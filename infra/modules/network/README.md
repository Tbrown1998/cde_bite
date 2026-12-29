# infra/modules/network

**In one sentence:** My private network in Frankfurt, where nothing can connect in and everything going out leaves from one fixed IP.

<p align="center"><img src="../../../docs/diagrams/gif/private_network.gif" alt="VPC, subnets, NAT, fixed IP, no way in" width="100%"></p>

How to read it:

- Orange box: the VPC. Dashed boxes: the two private subnets.
- Blue arrows: traffic out. S3 goes through the endpoint; everything else through the NAT gateway and its Elastic IP.
- Red arrow with a cross: nothing from the internet can open a connection in.

## Files

| File | What's in it |
|---|---|
| `main.tf` | The VPC, its subnets, the route table, the internet gateway and the S3 endpoint |
| `nat.tf` | The Elastic IP, and the NAT gateway with its route and flow log |
| `security.tf` | Firewall rules: the server's security group and the emptied default one |
| `flow_logs.tf` | The log bucket with its settings, and the VPC flow log |
| `endpoints.tf` | Optional private endpoints for Systems Manager, off by default |
| `variables.tf`, `outputs.tf`, `versions.tf` | Seven inputs, eleven outputs, provider versions |

## What makes it private

- No public subnets. A subnet is public only when its route table sends `0.0.0.0/0` to an internet gateway; mine send it to the NAT gateway instead.
- The internet gateway is used only by the regional NAT gateway's own route table, which AWS creates and manages.
- Subnets never hand out public IPs (`map_public_ip_on_launch = false`).
- No security group allows inbound traffic from the internet. The Airflow host's security group has no inbound rules at all.
- The default security group has no rules, so anything launched without its own group can't talk at all.
- I reach the Airflow host with SSM Session Manager port forwarding: the SSM agent on the host dials out on 443, so there is no SSH, no bastion and no open port.

## The address plan

| Range | Where | Addresses |
|---|---|---|
| `10.20.0.0/16` | The whole VPC | 65,536 |
| `10.20.0.0/20` | Private subnet A, `eu-central-1a` | 4,096. The server and its disk live here |
| `10.20.16.0/20` | Private subnet B, `eu-central-1b` | 4,096. Empty |

These are private addresses: they mean nothing outside my VPC, and nobody can reach them from the internet. I picked `10.20` to stay clear of the ranges Docker uses on the server (`172.17` to `172.31`) and the ones home routers use. The subnets are far bigger than one server needs, because a subnet can't be made larger later and addresses are free.

## Everything in state

23 resources with the runtime off, 26 with it on. In state each address starts with `module.network.`

**The network itself**

| Address | Name | Why it exists |
|---|---|---|
| `aws_vpc.main` | `cdebite-vpc` | The private network. `prevent_destroy` |
| `aws_subnet.private["eu-central-1a"]`, `["eu-central-1b"]` | `cdebite-private-a`, `cdebite-private-b` | One slice of the network per zone. Never hands out a public address |
| `aws_route_table.private` | `cdebite-private` | Decides where traffic from both subnets goes |
| `aws_route_table_association.private["eu-central-1a"]`, `["eu-central-1b"]` | | Ties each subnet to that table |
| `aws_internet_gateway.main` | `cdebite-igw` | The VPC's door to the internet. Only the NAT gateway uses it |
| `aws_vpc_endpoint.s3` | `cdebite-s3-gateway` | A free, private way to S3 |

**The way out**

| Address | Name | Why it exists |
|---|---|---|
| `aws_eip.nat` | `cdebite-nat-egress` | The one public address my traffic leaves from. `prevent_destroy`, because Snowflake trusts it |
| `aws_nat_gateway.regional[0]` | `cdebite-nat` | Lets the server start connections out. Runtime on only |
| `aws_route.private_default[0]` | | Sends everything that isn't for the VPC or S3 to the NAT gateway. Runtime on only |
| `aws_flow_log.nat[0]` | `cdebite-nat-flow-log` | Records what the NAT gateway passes on. Runtime on only |

**The firewall**

| Address | Name | Why it exists |
|---|---|---|
| `aws_security_group.airflow_host` | `cdebite-airflow-host` | The server's firewall. No inbound rule at all |
| `aws_vpc_security_group_egress_rule.airflow_https` | `airflow-out-https` | Out on 443: AWS, Snowflake, Google, Slack, registries |
| `aws_vpc_security_group_egress_rule.airflow_postgres` | `airflow-out-postgres` | Out on 5432: the Supabase database |
| `aws_default_security_group.default` | `cdebite-default-unused` | AWS makes a default group in every VPC. I take over mine and empty it, so nothing works by accident |
| `aws_security_group.endpoints`, `aws_vpc_security_group_ingress_rule.endpoints_from_airflow` | `cdebite-vpc-endpoints` | Ready for the optional endpoints: HTTPS in, from the server only. Free while unused |
| `aws_vpc_endpoint.ssm["ssm"]`, `["ssmmessages"]`, `["ec2messages"]` | `cdebite-ssm` and so on | Only with `ssm_interface_endpoints = true` and the runtime on |

**The record of traffic**

| Address | Name | Why it exists |
|---|---|---|
| `aws_flow_log.vpc` | `cdebite-vpc-flow-log` | Records every connection in the VPC, allowed or refused |
| `aws_s3_bucket.flow_logs` | `cdebite-flow-logs-<suffix>` | Where both logs go |
| `aws_s3_bucket_policy.flow_logs` | | Lets AWS's log service write, only for my account. Refuses plain HTTP |
| `aws_s3_bucket_lifecycle_configuration.flow_logs` | `expire-flow-logs` | Deletes logs after 30 days |
| `aws_s3_bucket_public_access_block.flow_logs`, `aws_s3_bucket_ownership_controls.flow_logs`, `aws_s3_bucket_server_side_encryption_configuration.flow_logs`, `aws_s3_bucket_versioning.flow_logs` | | Private, no ACLs, encrypted, versioned |

## Traffic out

| Destination | Path | Why |
|---|---|---|
| Amazon S3 (my buckets and the S3 source bucket) | S3 gateway endpoint (free) | Stays on the AWS network and skips the NAT gateway's per-GB charge |
| Everything else (Snowflake, Supabase pooler, Google Sheets, ECR, Docker Hub, GitHub, Slack, SSM) | Regional NAT gateway, from my Elastic IP | One fixed address that allowlists (Snowflake's network policy) can trust |

Host egress is limited by port: 443, and 5432 for dlt to read the Supabase pooler. These services publish no fixed IP ranges, so the port is the limit.

## One connection, followed out and back

A load task on the server opens a connection to Snowflake:

1. The server has only a private address in subnet A. Its security group checks the port. 443 is on the list, so it goes out.
2. The subnet's route table looks at the destination. It isn't in the VPC and it isn't S3, so the last route applies: send it to the NAT gateway.
3. The NAT gateway swaps the server's private address for my Elastic IP, and remembers which connection it did that for.
4. The NAT gateway's own route table sends it to the internet gateway, and it leaves AWS.
5. Snowflake sees my Elastic IP, finds it in its network policy, and checks the sign-in.
6. The answer comes back to the Elastic IP. The NAT gateway recognises the connection and passes it to the server. The security group lets it in because it's the reply to something the server started.

If someone on the internet sends something to the Elastic IP first, step 6 has nothing to match, so the NAT gateway drops it.

S3 traffic takes a different turn at step 2. The endpoint adds a more exact route for S3's addresses, so those requests go straight to S3 inside AWS. They arrive marked with the endpoint's ID, and my buckets refuse the server's role without that mark.

## Why a regional NAT gateway

A classic NAT gateway has to sit in a public subnet, so I'd need one just for it. A regional one belongs to the VPC and needs no subnet, which is how this network has no public subnet at all.

I run it in manual mode: I name the zone and give it the address. In automatic mode AWS adds addresses by itself, and the first one it added would be refused by Snowflake.

## The runtime switch

`infra/runtime.json` decides whether the runtime exists. With `"runtime_enabled": false` the NAT gateway, its route and its flow log are destroyed; the Elastic IP, VPC, subnets, security groups, S3 endpoint and VPC flow log stay. The host module reads the same file. I change it through a pull request like any other change, and CI applies it after my approval.

## Cost (Frankfurt list prices)

| Item | Price | Always on? |
|---|---|---|
| Elastic IP | 0.005 USD/hour, about 3.65 USD/month | Yes, so the egress address never changes |
| Regional NAT gateway, 1 AZ | 0.052 USD/hour + 0.052 USD/GB processed | Only while the runtime is on (about 6 USD/month at 4 hours a day, 38 USD/month if left on) |
| SSM interface endpoints (optional, off) | 3 x 0.012 USD/hour + 0.01 USD/GB | Only while the runtime is on and `ssm_interface_endpoints = true` |
| VPC, subnets, route tables, internet gateway, security groups, S3 gateway endpoint | Free | Yes |
| Flow logs to S3 | 0.25 USD/GB delivered + 0.047 USD/GB Parquet conversion + S3 storage | Cents at this size; files expire after 30 days |

## Flow logs

Two flow logs write Parquet files, partitioned by hour, to the `cdebite-flow-logs-*` bucket:

- `vpc/`: every network interface in the VPC, accepted and rejected traffic, 1-minute aggregation, with `pkt-srcaddr`, `pkt-dstaddr`, `pkt-dst-aws-service`, `flow-direction` and `traffic-path` (7 = gateway endpoint, 8 = internet gateway).
- `nat/`: the NAT gateway itself, while the runtime is on.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `runtime_enabled` | From `infra/runtime.json` | Whether the NAT gateway exists |
| `vpc_cidr` | `10.20.0.0/16` | The VPC's range |
| `private_subnets` | The two above | One subnet per zone |
| `nat_availability_zone` | `eu-central-1a` | The zone of the NAT gateway, the server and its disk. They have to match |
| `ssm_interface_endpoints` | `false` | Private endpoints for Systems Manager |
| `flow_log_retention_days` | `30` | How long logs are kept |
| `region` | `eu-central-1` | Frankfurt |

| Output | Read by |
|---|---|
| `s3_gateway_endpoint_id` | `storage`, for its bucket policies |
| `host_availability_zone` | `storage`, so the disk is made in the server's zone |
| `host_subnet_id`, `airflow_host_security_group_id` | `host` |
| `nat_egress_ip` | `infra/snowflake`, for the network rule |
| `vpc_id`, `vpc_cidr`, `private_subnet_ids`, `nat_gateway_id`, `runtime_enabled`, `flow_logs_bucket` | Me, when I check something |

## What CI may change

The apply role's `stack-network` policy can build everything here and switch the NAT gateway on and off. It can't delete the VPC, subnets or internet gateway, release the Elastic IP, delete the VPC flow log or delete the flow log bucket; those need my laptop. VPC and Elastic IP also carry `prevent_destroy`.

## Proving it

CI plans `infra/aws` on every pull request and every Monday. A plan with no changes means AWS still matches this code.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Read by | [infra/modules/storage](../storage/README.md) | The S3 endpoint ID for bucket policies |
| Read by | [infra/snowflake](../../snowflake/README.md) | The Elastic IP for the network policy |
| Read by | [infra/modules/host](../host/README.md) | Subnet and security group for the server |
| Reads | [infra/runtime.json](../../README.md) | Whether the NAT gateway exists |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Everything times out going out | Runtime off, NAT gateway gone | `aws ec2 describe-nat-gateways --region eu-central-1` | Runtime on through a pull request |
| Snowflake refuses the server's IP | Egress isn't the Elastic IP | `aws ec2 describe-nat-gateways --filter Name=tag:Project,Values=cdebite` shows the NAT and its address | Re-apply `infra/aws`; check the NAT has the EIP |
| Server's S3 requests denied | Not routed through the endpoint | `aws ec2 describe-route-tables --filters Name=tag:Project,Values=cdebite` | Re-apply `infra/aws`; both route tables need the endpoint |
| CI apply refused deleting something | On purpose: CI can't delete the VPC, subnets, IGW, EIP | Apply log | Do it from my laptop, deliberately |

Full networking picture, with allowlists and how I reach the server: [docs/networking.md](../../../docs/networking.md).
