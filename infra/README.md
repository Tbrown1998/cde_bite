# infra

**In one sentence:** Everything outside the code, written as Terraform: each folder here builds one part of AWS, Snowflake, GitHub or Google, and keeps its own record of what it built.

<p align="center"><img src="../docs/diagrams/png/terraform_stacks.png" alt="Every Terraform stack and which one reads which" width="80%"></p>

How to read it:

- Each purple, teal or yellow box is a root folder with its own state file; the big box is `aws/`, one root built from five modules.
- A solid arrow means the part on the right reads the outputs of the one on the left, so it is built after it.
- Dotted arrows: the state bucket that holds every state file, and the runtime switch that turns the NAT gateway and the server on or off.

Every folder has its own README: its files, every resource in its state, how it works, its inputs and outputs, and what to do when it breaks:
[bootstrap](bootstrap/README.md) · [github](github/README.md) · [ci](ci/README.md) · [google](google/README.md) · [aws](aws/README.md) · [account](modules/account/README.md) · [network](modules/network/README.md) · [storage](modules/storage/README.md) · [private_bucket](modules/private_bucket/README.md) · [iam](modules/iam/README.md) · [snowflake](snowflake/README.md) · [host](modules/host/README.md) · [slack](slack/README.md) (a Slack app manifest, not Terraform)

Terraform for everything outside the code. Each root folder has its own state file, all in one S3 bucket. The code for what I run in AWS lives in reusable modules that one root calls.

| Folder | What it manages | State key | Runs from |
|---|---|---|---|
| `bootstrap/` | State bucket (versioned, KMS encrypted, public access blocked, TLS only) and its KMS key | `bootstrap/terraform.tfstate` | Laptop, once |
| `google/` | Google Cloud project, Sheets and Drive APIs, the Sheets reader service account for dlt (no key) | `google/terraform.tfstate` | Laptop (gcloud) |
| `github/` | Repo settings, `protect-main` ruleset with required checks, Dependabot alerts, `production` environment, Actions variable and AWS role secrets | `github/terraform.tfstate` | Laptop (`gh auth token`) |
| `ci/` | GitHub OIDC provider, the plan, apply, image and dbt roles, and their permissions boundary | `ci/terraform.tfstate` | Laptop only; CI plans it |
| `aws/` | Everything I run in AWS, one module each: account guardrails, private network, storage, workload roles and the Airflow host. Also holds the release (`image_tag`) in `terraform.tfvars` | `aws/terraform.tfstate` | CI, after my approval |
| `snowflake/` | Snowflake warehouse, RAW, PROD, DEV, CI and ADMIN databases, LOADER, TRANSFORMER, CI_TRANSFORMER and REPORTER roles, the Airflow service user with its IP-locked network policy, the CI_DBT user for pull request builds, the storage integration and stage over landing (see `snowflake/README.md`) | `snowflake/terraform.tfstate` | CI, after my approval |

The modules `aws/` calls:

| Module | What it builds |
|---|---|
| [`modules/account`](modules/account/README.md) | S3 public access block, EBS encryption by default, IAM Access Analyzer, cost allocation tags, the `cdebite-monthly` budget (15 USD) with its alert topic |
| [`modules/network`](modules/network/README.md) | Private VPC: private subnets only, regional NAT gateway with a fixed Elastic IP, S3 gateway endpoint, host security groups, VPC flow logs to S3 |
| [`modules/storage`](modules/storage/README.md) | Data key `alias/cdebite-data`, landing (append-only) and ops buckets, ECR repository, the Airflow host's data volume |
| [`modules/iam`](modules/iam/README.md) | Workload roles: the Airflow host role with its instance profile and Snowflake's landing role, all under `/cdebite/` with the workload boundary |
| [`modules/host`](modules/host/README.md) | The Airflow host: launch template and Auto Scaling group of one Spot instance, private, SSM access only, running the release image with Docker Compose |
| [`modules/private_bucket`](modules/private_bucket/README.md) | One private, encrypted, versioned bucket (storage uses it for landing and ops) |

Each module gets its own AWS provider alias in `aws/providers.tf`, so every resource carries its own `Component` tag in cost reports. The modules hand each other their outputs directly; `snowflake/` reads the network, storage and iam outputs from the `aws` state through `terraform_remote_state`.

`runtime.json` is the runtime switch: the network and host modules read it to decide whether the NAT gateway and the Airflow host exist.

## Words I use here

| Word | What it means |
|---|---|
| Root | A folder I run `terraform` in. It has a backend (where its state lives) and providers (which cloud it talks to) |
| Module | A folder of reusable code with no state of its own. A root calls it and passes it values |
| State | Terraform's record of what it built: every resource, its real ID and its settings |
| Address | A resource's name inside state, such as `module.network.aws_vpc.main` |
| Plan | The list of changes Terraform would make. "No changes" means the real world matches the code |
| Apply | Making those changes |

## The files every root has

| File | What's in it |
|---|---|
| `backend.tf` | Where this root's state is stored: its own `key` in the shared bucket. The bucket, region and locking come from `backend.hcl`, so they are written once |
| `providers.tf` | The Terraform and provider versions, and how each provider is set up: region, default tags, how it signs in |
| `main.tf` (and files named after what they build) | The resources, or the modules it calls |
| `variables.tf` | Its inputs, with defaults |
| `terraform.tfvars` | The values that are mine to set: IDs, account names, the release. Nothing secret. Only roots that need it have one |
| `outputs.tf` | What it hands to other roots or to me |
| `.terraform.lock.hcl` | The exact provider versions and their checksums, so my laptop and CI use the same ones |

Terraform reads all the `.tf` files in a folder as one, so the split is only for people. Modules have `versions.tf` in place of the first two: a module has no state, and its caller passes the provider in.

## What's in state

Six state files hold 182 resources while the runtime is off, and 185 while it's on.

| Root | Resources | What they are | Full list |
|---|---|---|---|
| `bootstrap` | 10 | The state bucket and its six settings, its KMS key and alias, the random suffix in its name | [bootstrap](bootstrap/README.md#everything-in-state) |
| `ci` | 20 | The GitHub sign-in provider, 4 roles, 2 permission boundaries, and the policies that say what each role may do | [ci](ci/README.md#everything-in-state) |
| `github` | 11 | The repository, its default branch, the `main` ruleset, the `production` environment, 4 role secrets, 1 variable, Dependabot alerts | [github](github/README.md#everything-in-state) |
| `google` | 6 | The project, 3 APIs, the service account, the random suffix | [google](google/README.md#everything-in-state) |
| `aws` | 62 (65 with the runtime on) | `account` 9, `network` 23 (26), `storage` 20, `iam` 8, `host` 2 | [aws](aws/README.md#everything-in-state) |
| `snowflake` | 73 | 5 databases, 6 schemas, 4 roles, 50 grants, 2 users, the warehouse, and the link to landing | [snowflake](snowflake/README.md#everything-in-state) |

To see it for real:

```bash
cd infra/<folder>
terraform init -backend-config=../backend.hcl
terraform state list                                  # every address
terraform state show 'module.network.aws_vpc.main'    # one resource and its settings
```

To check that no README has fallen behind, this prints any resource in state that none of them names (no output means they all do):

```bash
terraform state list | grep -v 'data\.' | sed -E 's/\[[^]]*\]//g; s/module\.[a-z_]+\.//g' | sort -u |
  while read -r a; do grep -rqF "$a" .. --include=README.md || echo "missing: $a"; done
```

## Who reads whose state

| Reader | Reads | To get |
|---|---|---|
| `github` | `ci` | The role ARNs it writes as Actions secrets |
| `snowflake` | `aws` | The Elastic IP for its network rule, the landing bucket for its stage, the landing role and external ID for its integration, the server's role for the Airflow user |
| `aws` | Nothing. One value comes back from `snowflake` by hand | `snowflake_iam_user_arn` in `aws/terraform.tfvars`, because each side needs something the other one makes |

Inside `aws`, modules pass values straight to each other, so one plan shows a change and everything it affects.

## Using a stack

```bash
aws sso login                                  # state lives in S3, so every stack needs AWS
cd infra/<folder>
terraform init -backend-config=../backend.hcl  # shared bucket, region and locking
terraform plan
terraform apply
```

`backend.hcl` holds the settings every root shares; each root's `backend.tf` adds only its own `key`.

## How changes reach AWS

GitHub Actions signs in to AWS with short-lived OIDC tokens; no AWS keys are stored in GitHub.

| When | What runs | Role |
|---|---|---|
| Every pull request | `terraform plan` for `aws`, `bootstrap`, `ci` and `snowflake`, posted as one PR comment per folder | `cdebite-github-plan` (read only, no lock, can't read data or secrets) |
| Merge to `main`, or a manual run on `main` | Plan again; folders listed in `APPLY_STACKS` that have changes wait for my approval in the `production` environment, then apply | `cdebite-github-apply` (only in `production`, only from `main`) |
| Mondays 05:00 UTC | Plan `main` and fail if AWS has drifted from the code | `cdebite-github-plan` |

The apply job re-plans and compares a fingerprint of the changes with the plan I approved; if anything changed in between, it stops without applying.

`bootstrap/` and `ci/` stay laptop-only on purpose: one holds the state store, the other holds CI's own permissions, and a CI role that could edit its own permissions would have no real limit. A new folder becomes CI-applied by adding it to `apply_stacks` in `ci/variables.tf` with a policy for its resources (applied from my laptop), then to `APPLY_STACKS` and the plan matrix in `.github/workflows/terraform.yml`.

Every CI role carries the `cdebite-ci-boundary` permissions boundary: Frankfurt only, no reads of data files, SSM parameters or secrets, no changes to the CI roles, the boundaries or the OIDC provider, no access keys or users, and no deleting the state bucket, its history or its key. Any role CI creates must carry the `cdebite-workload-boundary` (read, add and decrypt only, no IAM), CI can't remove that boundary, and CI can never assume a workload role.

## How state is protected

- Locking: `use_lockfile = true` writes `<key>.tflock` next to the state while a run is active, so two runs can't write at once (S3 native locking, Terraform 1.11+, no DynamoDB).
- Recovery: bucket versioning keeps every earlier state; old versions expire after 90 days, keeping the latest 10.
- Encryption: the bucket's default encryption is my KMS key `alias/cdebite-tfstate`; the bucket policy refuses plain HTTP and uploads that ask for another key.
- Deletion: `prevent_destroy` on the bucket and on the GitHub repo.

Not in Terraform on purpose: the `DOCKERHUB_TOKEN` Actions secret and the SSM secrets (their values would be stored in state; `scripts/encrypt-secrets-with-data-key.sh` keeps them on my data key), and the "who can create pull requests" setting (not supported by the GitHub provider yet).

## Budget alerts

The account module creates the monthly budget `cdebite-monthly` and the SNS topic `cdebite-budget-alerts`
it emails through (50 % and 80 % of 15 USD spent, or the month's forecast over 15 USD). My
email address isn't in this repo: I subscribe it to the topic once, and AWS sends a link to
confirm it.

```bash
aws sns subscribe --region eu-central-1 --protocol email --notification-endpoint <my email> \
  --topic-arn "$(aws sns list-topics --region eu-central-1 --query 'Topics[?ends_with(TopicArn, `:cdebite-budget-alerts`)].TopicArn' --output text)"
```

To see whether the subscription is confirmed:

```bash
aws sns list-subscriptions --region eu-central-1 --query 'Subscriptions[?ends_with(TopicArn, `:cdebite-budget-alerts`)].SubscriptionArn' --output text
```

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Applied by | [.github/workflows/terraform.yml](../.github/workflows/README.md) | Plans on every PR; applies `APPLY_STACKS` after my approval |
| Builds what runs | [docker/](../docker/README.md), [airflow/](../airflow/README.md) | The server runs the release image named in `aws/terraform.tfvars` |
| Builds where data lives | [pipeline/extract/](../pipeline/extract/README.md), [pipeline/load/](../pipeline/load/README.md), [dbt/](../dbt/README.md) | Landing bucket, Snowflake databases, roles and users |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `Error acquiring the state lock` | Another run is active, or a crashed run left its lock | The message names the lock's owner and time | Wait; if the run is dead, `terraform force-unlock <id>` in that folder |
| `terraform-plan` check red on a PR | One stack failed to plan | The PR comment for that stack | Fix that stack; see its README's "When it breaks" |
| Monday drift check fails | Something was changed by hand in AWS or Snowflake (CI can't plan `github/` or `google/`, so I check those from my laptop) | The plan in the run summary shows what | Put the change in code, or apply to undo it |
| Apply waits and nothing happens | It needs my approval | The run page shows "Review deployments" | Approve it, or reject it if the plan looks wrong |
| Apply refused with "plan changed" | Something changed between my approval and the apply | Plan fingerprint lines in the log | Re-run on `main` and approve the new plan |
| `AccessDenied` in an apply | CI's policy for that stack lacks the action, or the boundary blocks it | The error names the action and the statement | See [infra/ci](ci/README.md#when-it-breaks) |
| `Error: Backend initialization required` | Forgot the shared backend settings | | `terraform init -backend-config=../backend.hcl` |
