# infra/modules/network

**In one sentence:** My private network in Frankfurt, where nothing can connect in and everything going out leaves from one fixed IP.

<p align="center"><img src="../../../docs/diagrams/gif/private_network.gif" alt="VPC, subnets, NAT, fixed IP, no way in" width="100%"></p>

<sub>Still picture: [PNG](../../../docs/diagrams/png/private_network.png) · Source: [private_network.mmd](../../../docs/diagrams/src/private_network.mmd) · [How to read my diagrams](../../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Orange box: the VPC. Dashed boxes: the two private subnets.
- Blue arrows: traffic out. S3 goes through the endpoint; everything else through the NAT gateway and its Elastic IP.
- Red arrow with a cross: nothing from the internet can open a connection in.

## What makes it private

- No public subnets. A subnet is public only when its route table sends `0.0.0.0/0` to an internet gateway; mine send it to the NAT gateway instead.
- The internet gateway is used only by the regional NAT gateway's own route table, which AWS creates and manages.
- Subnets never hand out public IPs (`map_public_ip_on_launch = false`).
- No security group allows inbound traffic from the internet. The Airflow host's security group has no inbound rules at all.
- The default security group has no rules, so anything launched without its own group can't talk at all.
- I reach the Airflow host with SSM Session Manager port forwarding: the SSM agent on the host dials out on 443, so there is no SSH, no bastion and no open port.

## Traffic out

| Destination | Path | Why |
|---|---|---|
| Amazon S3 (my buckets and the bootcamp source bucket) | S3 gateway endpoint (free) | Stays on the AWS network and skips the NAT gateway's per-GB charge |
| Everything else (Snowflake, Supabase pooler, Google Sheets, ECR, Docker Hub, GitHub, Slack, SSM) | Regional NAT gateway, from my Elastic IP | One fixed address that allowlists (Snowflake's network policy) can trust |

Host egress is limited by port: 443, and 5432 for dlt to read the Supabase pooler. These services publish no fixed IP ranges, so the port is the limit.

## The runtime switch

`infra/runtime.json` decides whether the runtime exists. With `"runtime_enabled": false` the NAT gateway, its route and its flow log are destroyed; the Elastic IP, VPC, subnets, security groups, S3 endpoint and VPC flow log stay. The host stack reads the same file. I change it through a pull request like any other change, and CI applies it after my approval.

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

## Proving it

CI plans `infra/aws` on every pull request and every Monday. A plan with no changes means AWS still matches this code.

## What CI may change

The apply role's `stack-network` policy can build everything here and switch the NAT gateway on and off. It can't delete the VPC, subnets or internet gateway, release the Elastic IP, delete the VPC flow log or delete the flow log bucket; those need my laptop. VPC and Elastic IP also carry `prevent_destroy`.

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
