# infra/ci

**In one sentence:** How GitHub Actions is allowed into AWS: the OIDC trust, the four CI roles (plan, apply, image, dbt) with their exact permissions, and the two permission boundaries that cap every role CI uses or creates.

<p align="center"><img src="../../docs/diagrams/png/aws_roles.png" alt="Every AWS role, who may use it, and the boundary that caps it" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/aws_roles.png) · Source: [aws_roles.mmd](../../docs/diagrams/src/aws_roles.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Left: who signs in (me, GitHub Actions, the Airflow server, Snowflake).
- Middle: the role each one gets.
- Dashed lines: the boundary that sets the most each role could ever do, whatever its own policy says.

## How CI signs in

GitHub gives each job a short-lived signed token that says which repo, branch, event and environment it came from. AWS checks that token against the OIDC provider made here and, if the role trusts that exact repository and context (exact matches only, no wildcards), hands out credentials for one hour. No AWS keys are stored in GitHub.

| Role | Trusted for | Can do |
|---|---|---|
| `cdebite-github-plan` | Pull requests from my repo, and `main` (after a merge, the weekly drift check) | AWS read only plus the state it needs; no data, SSM parameters or secrets |
| `cdebite-github-apply` | Only the `production` environment on `main` | Change the stacks in `apply_stacks`, through one policy per stack (some inline, some managed `cdebite-ci-stack-*`) |
| `cdebite-github-image` | Only pushes to `main` | Push to the `cdebite-airflow` ECR repository |
| `cdebite-github-dbt` | Pull requests from my repo | No AWS permissions at all. Snowflake trusts it as the user `CI_DBT` |

## The two boundaries

`cdebite-ci-boundary` caps every CI role:

- Frankfurt only.
- No reads of data files, SSM parameters or secrets.
- Can't change the CI roles, the boundaries or the OIDC provider.
- Can't create users or access keys.
- Can't delete the state bucket, its history or its key.
- Any role it creates must carry the workload boundary, and it can never assume a workload role.

`cdebite-workload-boundary` caps every role my workloads use (the Airflow server, Snowflake's landing role): read, add and decrypt only, no IAM.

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
