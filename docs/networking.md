# Networking: what can reach what

My pipeline runs in a private network in Frankfurt. Three rules hold everywhere:

1. **Nothing on the internet can open a connection in.** No public subnet, no public IP, no
   inbound firewall rule, no SSH.
2. **Everything going out leaves from one fixed IP address** (Elastic IP `63.189.158.88`), on
   two ports only: 443 (HTTPS) and 5432 (Postgres).
3. **S3 traffic never leaves AWS.** It goes through a free gateway endpoint inside my network.

The Terraform is in [infra/modules/network](../infra/modules/network/README.md). Words like VPC, subnet and
NAT are in the [glossary](glossary.md).

## The network

<img src="diagrams/gif/private_network.gif" alt="The private network" width="100%">

<sub>Source: [private_network.mmd](diagrams/src/private_network.mmd)</sub>

| Piece | Setting | What it's for |
|---|---|---|
| VPC `cdebite-vpc` | `10.20.0.0/16`, `eu-central-1` | My own private network inside AWS |
| Subnet `cdebite-private-a` | `10.20.0.0/20`, zone `eu-central-1a` | Where the Airflow server runs |
| Subnet `cdebite-private-b` | `10.20.16.0/20`, zone `eu-central-1b` | Empty, ready for anything that needs two zones |
| Regional NAT gateway | Manual mode, zone a, Elastic IP `63.189.158.88` | Lets the server start connections out, never the reverse; exists only while the runtime is on |
| Internet gateway | Used only by the NAT gateway's own route table | The door the NAT uses; no subnet routes to it directly |
| S3 gateway endpoint | On both private route tables | S3 without the internet and without the NAT's per-GB charge |
| Security group `cdebite-airflow-host` | No inbound rule; outbound 443 and 5432 only | The server's firewall |
| Default security group | No rules at all | Anything launched by mistake without a group can't talk |
| VPC flow logs | Every connection, accepted and rejected, Parquet in S3, 30 days | The record of who talked to whom |

A subnet is "public" only when its route table sends internet traffic (`0.0.0.0/0`) straight
to an internet gateway. Mine send it to the NAT gateway, so both subnets are private.

## Traffic out, destination by destination

| Destination | Port | Path | Signed in as |
|---|---|---|---|
| My landing and ops buckets | 443 | S3 gateway endpoint | Instance role |
| Bootcamp source bucket (another AWS account) | 443 | S3 gateway endpoint | Bootcamp access key from Parameter Store |
| ECR image layers | 443 | S3 gateway endpoint (ECR stores layers in S3) | Instance role |
| ECR, SSM, STS, EC2 APIs | 443 | NAT gateway | Instance role |
| Snowflake | 443 | NAT gateway, from the Elastic IP | `AIRFLOW_HOST` user, workload identity, IP locked |
| Supabase session pooler | 5432 | NAT gateway | Supabase user and password from Parameter Store |
| Google Sheets API | 443 | NAT gateway | Google service account key from Parameter Store |
| Slack webhook | 443 | NAT gateway | Webhook URL from Parameter Store |
| GitHub (Docker Compose download at boot) | 443 | NAT gateway | None, checksum verified |

These services publish no fixed IP ranges, so the security group limits ports, not addresses.

## Allowlists: who trusts my fixed IP

<img src="diagrams/gif/allowlists.gif" alt="Snowflake accepts the pipeline only from my fixed IP" width="100%">

<sub>Source: [allowlists.mmd](diagrams/src/allowlists.mmd)</sub>

- **Snowflake.** The user `AIRFLOW_HOST` has the network policy `AIRFLOW_HOST_ONLY`, which
  allows one network rule: my Elastic IP, read from the network stack's output. The same AWS
  identity signing in from anywhere else is refused. That's why the Elastic IP is always on,
  even with the runtime off: a new IP would mean a new allowlist.
- **CI users** (`CI_DBT`, `CI_TERRAFORM_PLAN`, `CI_TERRAFORM_APPLY`) have no IP lock: GitHub's
  runner addresses change all the time. They're protected instead by needing an OIDC token
  that only GitHub Actions in my repo can get.

## Reaching the server

<img src="diagrams/gif/reaching_the_host.gif" alt="SSM port forwarding" width="100%">

<sub>Source: [reaching_the_host.mmd](diagrams/src/reaching_the_host.mmd)</sub>

The SSM agent on the server keeps a connection out to AWS Systems Manager. My laptop asks
Systems Manager, signed with my SSO session, to forward a port, and Systems Manager relays the
traffic both ways. No inbound port, no SSH key, no bastion host, and every session is logged by
AWS.

```bash
bash scripts/airflow-host.sh tunnel   # Airflow UI on http://localhost:8080
bash scripts/airflow-host.sh shell    # a shell on the server
```

Both need the Session Manager plugin for the AWS CLI ([install steps](../infra/modules/host/README.md#operating-it)).

## The runtime switch

`infra/runtime.json` decides whether the runtime exists. Off: the NAT gateway and the server
are destroyed. The VPC, subnets, security groups, S3 endpoint, VPC flow log and Elastic IP
stay, so switching back on gives the same addresses and the same allowlist.

## Proving it

- CI plans `infra/aws` on every pull request and every Monday: no changes means the network still matches this page.
- The VPC flow logs in S3 show every connection the network made, and anything that knocked on the Elastic IP.
- Snowflake's login history shows every Airflow sign-in coming from the Elastic IP.

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Every extract fails with a timeout | Runtime off, or NAT gateway missing | `cat infra/runtime.json`; `aws ec2 describe-nat-gateways --region eu-central-1` | Switch the runtime on through a pull request |
| Snowflake: "IP not allowed" or network policy error | Traffic left from a different IP | `aws ec2 describe-nat-gateways --filter Name=tag:Project,Values=cdebite` shows the egress IP | Make sure the server is in `cdebite-private-a` and the Elastic IP is attached to the NAT |
| S3 "Access Denied" from the server | Request didn't come through the S3 endpoint (bucket policy demands it) | `aws ec2 describe-route-tables --filters Name=tag:Project,Values=cdebite` | Re-apply `infra/aws`; check both route tables have the endpoint |
| `airflow-host.sh tunnel` hangs | Session Manager plugin missing, or the SSM agent can't reach out | `bash scripts/airflow-host.sh status` shows the agent | Install the plugin; if the agent is offline, check the NAT gateway exists |
| Supabase extract: "connection refused" or banned | The pooler banned the IP after failed logins | Supabase dashboard, or retry later | Fix the password in Parameter Store, wait for the ban to lift |

## Docs

- VPC and subnets: https://docs.aws.amazon.com/vpc/latest/userguide/configure-subnets.html
- NAT gateways: https://docs.aws.amazon.com/vpc/latest/userguide/vpc-nat-gateway.html
- S3 gateway endpoints: https://docs.aws.amazon.com/vpc/latest/privatelink/vpc-endpoints-s3.html
- Session Manager port forwarding: https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-sessions-start.html
- Snowflake network policies: https://docs.snowflake.com/en/user-guide/network-policies
