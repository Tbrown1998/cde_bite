# infra/aws

**In one sentence:** The root that builds everything I run in AWS, by calling five modules in one plan and passing each one what it needs from the others.

<p align="center"><img src="../../docs/diagrams/png/terraform_stacks.png" alt="The aws root and its five modules, and what reads what" width="80%"></p>

How to read it:

- The big box is this folder. The five boxes inside are its modules.
- An arrow means the part it points at uses the outputs of the part it comes from, so it's built second.
- `runtime.json` feeds two modules: it decides whether the NAT gateway and the server exist.

## Files

| File | What's in it |
|---|---|
| `backend.tf` | This root's state key, `aws/terraform.tfstate` |
| `providers.tf` | Versions, my shared tags, and five copies of the AWS provider, one per module |
| `main.tf` | Reads `../runtime.json` and calls the five modules, showing exactly what each one gets from the others |
| `variables.tf` | Three inputs: the region, the release and Snowflake's AWS user |
| `terraform.tfvars` | The values of the last two. This is the file a release changes |
| `outputs.tf` | One output per module, passed on whole |

## How the five modules connect

| Order | Module | Gets | Gives |
|---|---|---|---|
| 1 | [`account`](../modules/account/README.md) | Nothing | Guardrails for the whole account. No other module reads it |
| 1 | [`network`](../modules/network/README.md) | The runtime switch | Subnet, security group, S3 endpoint, Availability Zone, Elastic IP |
| 2 | [`storage`](../modules/storage/README.md) | `network`: the S3 endpoint and the zone | Key, buckets, image registry, data disk |
| 3 | [`iam`](../modules/iam/README.md) | `storage`: the exact key, buckets and registry each role may use | The server's instance profile, Snowflake's landing role |
| 4 | [`host`](../modules/host/README.md) | `network`, `storage`, `iam`, the runtime switch and the release | The server |

I don't write that order anywhere. Terraform works it out from which module uses which output, then builds what it can at the same time.

An example of why it's one root: if the S3 endpoint were ever replaced, its ID would change in `network`, the bucket policies in `storage` would change with it, and I'd see both in the same plan. With separate roots, I'd have to remember to apply the second one.

## Five providers, one per module

AWS puts a resource's tags on the bill, and I want to see what each part costs. Default tags belong to a provider, so each module gets its own copy of the AWS provider with its own `Component` tag:

| Provider alias | `Component` tag | `Environment` tag |
|---|---|---|
| `aws.account` | `account` | `shared` |
| `aws.network` | `network` | `shared` |
| `aws.storage` | `storage` | `shared` |
| `aws.iam` | `iam` | `shared` |
| `aws.host` | `airflow` | `prod` |

`Project`, `Owner`, `ManagedBy` and `Repo` are the same on all five. A few resources set their own `Component` on top: the server's role and its data disk say `airflow`, because the server may only attach a disk that carries that tag.

## The two switches

| Switch | Where | What it does |
|---|---|---|
| Runtime | `runtime_enabled` in [`../runtime.json`](../runtime.json) | `false` removes the NAT gateway and the server, the two parts that cost money by the hour. Everything that holds data stays |
| Release | `image_tag` in `terraform.tfvars` | Names the image the server runs: the first 12 characters of a commit on `main` |

The server exists only when the runtime is on and a release is named. When both are true, the plan looks the image up in ECR first and fails if it isn't there. ECR keeps only the newest images, so before switching on after a long break I check that the release still exists:

```bash
aws ecr describe-images --region eu-central-1 --repository-name cdebite-airflow \
  --filter tagStatus=TAGGED --query 'sort_by(imageDetails, &imagePushedAt)[].imageTags[]' --output text
```

## Everything in state

58 resources with the runtime off, 61 with it on. Every address starts with its module, and each module's README explains its own:

| Address starts with | How many | What they are |
|---|---|---|
| `module.account` | 9 | [Guardrails, cost tags, budget](../modules/account/README.md#everything-in-state) |
| `module.network` | 21, or 24 with the runtime on | [VPC, subnets, routes, firewall rules, Elastic IP, flow logs](../modules/network/README.md#everything-in-state) |
| `module.storage` | 4 | [Registry, data disk, name suffix](../modules/storage/README.md#everything-in-state) |
| `module.storage.module.landing_bucket` | 7 | [One private bucket](../modules/private_bucket/README.md#everything-in-state) |
| `module.storage.module.ops_bucket` | 7 | [The same module again](../modules/private_bucket/README.md#everything-in-state) |
| `module.iam` | 8 | [The two workload roles](../modules/iam/README.md#everything-in-state) |
| `module.host` | 2 | [Launch template and Auto Scaling group](../modules/host/README.md#everything-in-state) |

The three that come and go with the runtime are `module.network.aws_nat_gateway.regional[0]`, `module.network.aws_route.private_default[0]` and `module.network.aws_flow_log.nat[0]`. The Auto Scaling group stays in state either way and just asks for 0 servers.

## Inputs and outputs

| Input | Value | What it sets |
|---|---|---|
| `region` | `eu-central-1` | Frankfurt, for every module |
| `image_tag` | In `terraform.tfvars` | The release. Empty keeps the server off |
| `snowflake_iam_user_arn` | In `terraform.tfvars` | The AWS user Snowflake reads my landing bucket as. It comes from `terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn` |

| Output | Read by |
|---|---|
| `network` | [infra/snowflake](../snowflake/README.md), for the Elastic IP |
| `storage` | [infra/snowflake](../snowflake/README.md), for the landing bucket |
| `iam` | [infra/snowflake](../snowflake/README.md), for the role ARNs and external ID. Marked sensitive, so Terraform hides it in plans |
| `account`, `host` | Me, when I want a name or an ARN |

`terraform output -json iam` prints the hidden one when I need it.

## Running it

CI plans this folder on every pull request and applies it after I approve. From my laptop I only plan:

```bash
aws sso login
cd infra/aws
terraform init -backend-config=../backend.hcl
terraform plan
```

Some changes need my laptop on purpose, because CI's role isn't allowed to make them: deleting the VPC, a bucket, the key or the data disk, or releasing the Elastic IP. Those also carry `prevent_destroy` where losing them would hurt most, so I'd have to remove that line first.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Calls | [infra/modules](../README.md) | The five modules above |
| Reads | [infra/runtime.json](../README.md) | Whether the runtime is on |
| Read by | [infra/snowflake](../snowflake/README.md) | Three outputs, through state |
| Permissions from | [infra/ci](../ci/README.md) | The apply role's policies, one per module, and the boundary its roles carry |
| Applied by | [.github/workflows/terraform.yml](../../.github/workflows/README.md) | After my approval |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Plan fails looking up the image in ECR | `image_tag` names an image ECR no longer keeps, or never had | The `aws ecr describe-images` command above | Set `image_tag` to a tag that's there |
| Plan wants to remove the NAT gateway and set the group to 0 | `runtime.json` says `false` | `cat infra/runtime.json` | Expected when switching off |
| Only tags change across a whole module | A provider alias or the shared tags changed | The diff in `providers.tf` | Fine if it was on purpose; the bill splits by the new value from then on |
| `Instance cannot be destroyed` | The plan would delete something with `prevent_destroy` | The message names the address | Find out why the plan wants that before touching the line. It's usually a renamed resource |
| `AccessDenied` in the apply | CI's policy for that module lacks the action | The error names it | [infra/ci](../ci/README.md#when-it-breaks) |
