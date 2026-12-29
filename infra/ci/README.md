# infra/ci

**In one sentence:** How GitHub Actions is allowed into AWS: the OIDC trust, the four CI roles (plan, apply, image, dbt) with their exact permissions, and the two permission boundaries that cap every role CI uses or creates.

<p align="center"><img src="../../docs/diagrams/png/aws_roles.png" alt="Every AWS role, who may use it, and the boundary that caps it" width="100%"></p>

How to read it:

- Left: who signs in (me, GitHub Actions, the Airflow server, Snowflake).
- Middle: the role each one gets.
- Dashed lines: the boundary that sets the most each role could ever do, whatever its own policy says.

## Files

| File | What's in it |
|---|---|
| `backend.tf` | This root's state key, `ci/terraform.tfstate` |
| `providers.tf` | Versions, region and tags (`Component=ci`) |
| `main.tf` | The sign-in provider for GitHub, who may use each role, and the four roles |
| `policies.tf` | What each role may do |
| `boundary.tf` | The two ceilings: the most any CI role, and any role CI creates, could ever do |
| `variables.tf`, `terraform.tfvars` | The inputs. The tfvars holds two public GitHub IDs |
| `outputs.tf` | The role ARNs and two values other roots are checked against |

## How CI signs in

GitHub gives each job a short-lived signed token that says which repo, branch, event and environment it came from. AWS checks that token against the OIDC provider made here and, if the role trusts that exact repository and context (exact matches only, no wildcards), hands out credentials for one hour. No AWS keys are stored in GitHub.

| Role | Trusted for | Can do |
|---|---|---|
| `cdebite-github-plan` | Pull requests from my repo, and `main` (after a merge, the weekly drift check) | AWS read only plus the state it needs; no data, SSM parameters or secrets |
| `cdebite-github-apply` | Only the `production` environment on `main` | Change the stacks in `apply_stacks`, through one policy per stack (some inline, some managed `cdebite-ci-stack-*`) |
| `cdebite-github-image` | Only pushes to `main` | Push to the `cdebite-airflow` ECR repository |
| `cdebite-github-dbt` | Pull requests from my repo | No AWS permissions at all. Snowflake trusts it as the user `CI_DBT` |

The context in that table comes from the token's `sub` field, and a role compares it letter by letter. For a pull request it reads `repo:<owner>@<owner id>/<repo>@<repo id>:pull_request`. The two numeric IDs matter: if someone took over a deleted account or repo name, they'd have the same name but not the same number, and AWS would refuse them.

What happens in a job, step by step:

1. The job asks GitHub for a token. GitHub fills in the repo, the event, the branch and the environment. The job can't change them.
2. The job sends the token to AWS and names a role.
3. AWS checks GitHub's signature, that the token was made for AWS, and that `sub` is on the role's list.
4. AWS returns credentials that stop working after an hour. Nothing is saved anywhere.

## Everything in state

20 resources:

| Address | Real name | Why it exists |
|---|---|---|
| `aws_iam_openid_connect_provider.github` | `token.actions.githubusercontent.com` | Tells AWS to accept tokens GitHub signs |
| `aws_iam_role.plan` | `cdebite-github-plan` | Terraform plans |
| `aws_iam_role.apply` | `cdebite-github-apply` | Terraform applies, after my approval |
| `aws_iam_role.image` | `cdebite-github-image` | Image pushes from `main` |
| `aws_iam_role.dbt` | `cdebite-github-dbt` | dbt builds on pull requests |
| `aws_iam_policy.ci_boundary` | `cdebite-ci-boundary` | The ceiling on the four roles above |
| `aws_iam_policy.workload_boundary` | `cdebite-workload-boundary` | The ceiling on every role CI creates |
| `aws_iam_role_policy_attachment.read_only["plan"]` and `["apply"]` | AWS's `ReadOnlyAccess` | A plan has to read every setting it compares. The boundary takes the data reads back out |
| `aws_iam_role_policy.plan_state` | `read-terraform-state` | Read every state file, and decrypt it |
| `aws_iam_role_policy.apply_state` | `write-terraform-state` | Read, write and lock the state of the stacks CI applies, and no others |
| `aws_iam_role_policy.apply_account` | `stack-account` | Build `modules/account` |
| `aws_iam_policy.apply_account_cost`, `aws_iam_role_policy_attachment.apply_account_cost` | `cdebite-ci-stack-account-cost` | Build the budget and its alert topic |
| `aws_iam_role_policy.apply_network` | `stack-network` | Build `modules/network` |
| `aws_iam_role_policy.apply_storage` | `stack-storage` | Build `modules/storage` |
| `aws_iam_role_policy.apply_iam` | `stack-iam` | Build `modules/iam` |
| `aws_iam_policy.apply_host`, `aws_iam_role_policy_attachment.apply_host` | `cdebite-ci-stack-host` | Build `modules/host` |
| `aws_iam_role_policy.image_push` | `push-airflow-image` | Push to one ECR repository |

## What each role may do

### `cdebite-github-plan`

Reads AWS settings and every state file. It changes nothing, and it can't even take the state lock, so plans run with `-lock=false`.

### `cdebite-github-apply`

One policy per module, so I can see what each part needs and what CI can't do to it:

| Policy | May | On purpose, may not |
|---|---|---|
| `write-terraform-state` | Read and write the state of `aws` and `snowflake`, and make and delete their lock files | Write the state of `bootstrap`, `ci`, `github` or `google` |
| `stack-account` | Switch on the public access block and disk encryption, create the access analyzer, activate cost tags | Switch disk encryption off or delete the analyzer |
| `cdebite-ci-stack-account-cost` | Change the `cdebite-monthly` budget and the `cdebite-budget-alerts` topic | Touch any other budget or topic, or delete the topic |
| `stack-network` | Create network parts; change or delete parts tagged `Project=cdebite`, including the NAT gateway and its flow log | Delete the VPC, a subnet, the internet gateway or the VPC flow log, or release the Elastic IP |
| `stack-storage` | Create and change the key, the buckets, the registry and the data disk | Delete any of them |
| `stack-iam` | Create, change and delete roles under `/cdebite/` that carry the workload boundary, and hand them to EC2 | Create a role without the boundary, or anywhere else |
| `cdebite-ci-stack-host` | Create, change and delete the launch template and the one Auto Scaling group | Touch another group, or restart a running server on a new release. I do that from my laptop |

When it creates something, AWS has no ID to check yet. Those rules check the tags in the request, or for network parts only the action and the region. That's why every resource carries `Project=cdebite`.

The host policy also has `ec2:RunInstances`. Auto Scaling tests a launch as whoever changes the group before it accepts the change, so without it the apply fails. The real server is started by AWS's own Auto Scaling role.

### `cdebite-github-image`

Signs in to ECR, and uploads layers and images to `cdebite-airflow`. ECR refuses to overwrite a tag, so it can add a release but not change one.

### `cdebite-github-dbt`

Nothing in AWS. It exists because Snowflake trusts an AWS identity: the job signs a "who am I" request as this role, and Snowflake lets it in as `CI_DBT`.

## The two boundaries

A boundary never grants anything. AWS allows an action only when the role's policy and its boundary both do, so a mistake in a policy still stops at the boundary.

`cdebite-ci-boundary` starts from "everything" and refuses:

| Statement | Refuses |
|---|---|
| `DenyOutsideFrankfurt` | Any region but `eu-central-1`. Services that have no region, such as IAM and billing, are exempt |
| `DenyDataReadsOutsideState` | Reading files in any bucket except the state bucket |
| `DenySecretReads` | Reading any SSM parameter, except the public ones AWS publishes (the server image ID is one) |
| `DenyOtherDataReads` | Reading Secrets Manager, log events, query results, tables or Windows passwords |
| `ProtectCiIdentity` | Changing the CI roles, either boundary, the `cdebite-ci-stack-*` policies or the GitHub sign-in provider |
| `OnlyBoundedRoles`, `KeepWorkloadBoundary` | Creating a role without the workload boundary, or taking it off |
| `NeverAssumeWorkloadRoles` | Becoming a role it built. CI can create the role that reads secrets, but never read one |
| `DenyLongLivedCredentials` | Creating users, access keys, passwords or new sign-in providers |
| `ProtectStateBucket`, `ProtectStateKey` | Deleting the state bucket or its history, or loosening it or its key |
| `DenyAccountSettings` | Account contact and region settings |

`cdebite-workload-boundary` works the other way round: it lists the only actions a workload role could ever have, and refuses the rest. The list is reading and adding files in S3, using a key, reading parameters, the Session Manager agent's calls, pulling images, attaching a disk, writing logs and metrics, and asking "who am I". There's no delete and no IAM in it, and it only works in Frankfurt.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `github_owner`, `repository_name` | `Tbrown1998`, `cde_bite` | The one repo the roles trust |
| `github_owner_id`, `repository_id` | In `terraform.tfvars` | The numeric IDs in the token's `sub` |
| `use_immutable_subject` | `true` | Whether `sub` includes those IDs. New repos do |
| `state_bucket` | The bucket in `../backend.hcl` | Which bucket the state policies name |
| `apply_stacks` | `aws`, `snowflake` | Which roots CI may apply |
| `host_group_name` | `cdebite-airflow-host` | The one Auto Scaling group CI may change |
| `ecr_repository_name` | `cdebite-airflow` | The one repository the image role pushes to |
| `dbt_role_name` | `cdebite-github-dbt` | Must match `ci_dbt_role_name` in `infra/snowflake` |
| `workload_role_path` | `/cdebite/` | Where CI may create roles |
| `max_session_seconds` | `3600` | One hour, the shortest AWS allows |
| `region` | `eu-central-1` | The region the boundaries allow |

| Output | Read by |
|---|---|
| `plan_role_arn`, `apply_role_arn`, `image_role_arn`, `dbt_role_arn` | [infra/github](../github/README.md), which saves them as Actions secrets |
| `workload_boundary_arn` | Reference: the boundary `modules/iam` puts on its roles, which it finds by name |
| `oidc_subject_prefix` | Me, when a sign-in is refused and I compare it with the token |

## Running it

```bash
aws sso login
cd infra/ci
terraform init -backend-config=../backend.hcl
terraform plan
terraform apply
```

Laptop only, on purpose: a CI role that could edit its own permissions would have no real limit. CI still plans this folder on every PR so I can see the diff.

To let CI apply a new folder:

1. Add it to `apply_stacks` in `variables.tf` with a policy for its resources, and apply from my laptop.
2. Add it to `APPLY_STACKS` and the plan matrix in `.github/workflows/terraform.yml`.

New per-stack permissions go in a managed policy `cdebite-ci-stack-<name>`: inline policies on one role are capped at 10,240 characters in total.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/bootstrap](../bootstrap/README.md) | State bucket and key, for the state permissions |
| Read by | [infra/github](../github/README.md) | Role ARNs, written as Actions secrets |
| Used by | [.github/workflows](../../.github/workflows/README.md) | Every AWS sign-in from CI |
| Trusted by | [infra/snowflake](../snowflake/README.md) | The plan, apply and dbt roles sign in to Snowflake as `CI_TERRAFORM_PLAN`, `CI_TERRAFORM_APPLY` and `CI_DBT` |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The job's branch, event or environment isn't the one the role trusts | The failed job's log names the role and the token's `sub` | Run from the right context, or fix the trust here |
| Apply fails with `AccessDenied` on a new resource | The stack's policy lacks that action | The error names the action | Add it here, apply from my laptop, re-run |
| Apply fails `explicitly denied ... boundary` | The boundary blocks it on purpose | The statement Sid in the error | Do it from my laptop if it really is needed |
| `LimitExceeded: inline policy size` | The 10,240-character cap | `aws iam list-role-policies --role-name cdebite-github-apply` | Move a stack's policy to a managed `cdebite-ci-stack-<name>` |
