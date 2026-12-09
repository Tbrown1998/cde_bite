# infra/network

My private network in Frankfurt (eu-central-1). Nothing in it accepts a connection from the internet, and everything that leaves goes out through one fixed IP address.

```mermaid
flowchart LR
  laptop["My laptop<br/>(AWS CLI + Session Manager plugin)"]
  internet(("Internet<br/>Snowflake, Supabase,<br/>Google, GitHub, Docker Hub"))
  s3[("Amazon S3")]
  ssm["AWS Systems Manager"]

  subgraph vpc["VPC cdebite-vpc 10.20.0.0/16"]
    igw["Internet gateway"]
    nat["Regional NAT gateway<br/>manual mode, AZ a<br/>Elastic IP (fixed)"]
    s3ep["S3 gateway endpoint"]
    subgraph a["cdebite-private-a 10.20.0.0/20 (eu-central-1a)"]
      airflow["Airflow host<br/>no public IP, no inbound"]
      airbyte["Airbyte host<br/>inbound 8000 from Airflow only"]
    end
    subgraph b["cdebite-private-b 10.20.16.0/20 (eu-central-1b)"]
      spare["empty, for anything<br/>that needs 2 AZs"]
    end
  end

  airflow -- "8000" --> airbyte
  airflow & airbyte -- "0.0.0.0/0" --> nat --> igw --> internet
  airflow & airbyte -- "S3 prefix list" --> s3ep --> s3
  airflow & airbyte -. "agent dials out on 443" .-> ssm
  laptop -. "port forwarding tunnel" .-> ssm
```

## What makes it private

- No public subnets. A subnet is public only when its route table sends `0.0.0.0/0` to an internet gateway; mine send it to the NAT gateway instead.
- The internet gateway is used only by the regional NAT gateway's own route table, which AWS creates and manages.
- Subnets never hand out public IPs (`map_public_ip_on_launch = false`).
- No security group allows inbound traffic from the internet. The only inbound rule in the VPC is Airbyte's API (port 8000) from the Airflow host's security group.
- The default security group has no rules, so anything launched without its own group can't talk at all.
- I reach the hosts with SSM Session Manager port forwarding: the SSM agent on the host dials out on 443, so there is no SSH, no bastion and no open port.

## Traffic out

| Destination | Path | Why |
|---|---|---|
| Amazon S3 | S3 gateway endpoint (free) | Stays on the AWS network and skips the NAT gateway's per-GB charge |
| Everything else (Snowflake, Supabase pooler, Google Sheets, ECR, Docker Hub, GitHub, Slack, SSM) | Regional NAT gateway, from my Elastic IP | One fixed address that allowlists (Snowflake's network policy) can trust |

Host egress is limited by port: 443 for both hosts, 5432 from Airbyte to the Supabase pooler, 8000 from Airflow to Airbyte. These services publish no fixed IP ranges, so the port is the limit.

## The runtime switch

`infra/runtime.json` decides whether the runtime exists. With `"runtime_enabled": false` the NAT gateway, its route and its flow log are destroyed; the Elastic IP, VPC, subnets, security groups, S3 endpoint and VPC flow log stay. The host stacks read the same file. I change it through a pull request like any other change, and CI applies it after my approval.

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

```bash
bash scripts/probe-network.sh   # throwaway t4g.nano: no public IP, egress IP = my Elastic IP, S3 reachable
bash scripts/check-network.sh   # every rule above, the CI permissions, no drift, cost right now
```

## What CI may change

The apply role's `stack-network` policy can build everything here and switch the NAT gateway on and off. It can't delete the VPC, subnets or internet gateway, release the Elastic IP, delete the VPC flow log or delete the flow log bucket; those need my laptop. VPC and Elastic IP also carry `prevent_destroy`.
