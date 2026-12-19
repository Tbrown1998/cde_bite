# Security: who can sign in to what

Four rules shape every permission in this project:

1. **No stored keys for my own systems.** Every sign-in to AWS, Snowflake and GitHub uses a
   short-lived credential. The only long-lived secrets are the ones outside services hand me
   (Supabase password, bootcamp access key, Google service account key, Slack webhook, Docker
   Hub token), and those are encrypted with my own key.
2. **Every role does one job.** Each role names the exact buckets, prefixes, secrets and
   Snowflake schemas it needs, and is refused the rest.
3. **A boundary caps every role CI can touch,** so even a mistake in a policy can't hand out
   more than the boundary allows.
4. **Nothing reaches production without my approval.**

Words like role, OIDC and KMS are in the [glossary](glossary.md).

## Every sign-in

<img src="diagrams/gif/sign_in_map.gif" alt="Every sign-in, none with a stored key" width="100%">

<sub>Source: [sign_in_map.mmd](diagrams/src/sign_in_map.mmd)</sub>

| Who | Signs in to AWS with | Signs in to Snowflake as | Stored secret? |
|---|---|---|---|
| Me, on my laptop | AWS Identity Center (`aws sso login`), `AdministratorAccess`, 4 hour session | `LAPTOP_ADMIN` (workload identity on my SSO role) | None |
| GitHub Actions, plan | OIDC token, role `cdebite-github-plan` | `CI_TERRAFORM_PLAN` | None |
| GitHub Actions, apply | OIDC token, role `cdebite-github-apply`, only in the `production` environment | `CI_TERRAFORM_APPLY` | None |
| GitHub Actions, image | OIDC token, role `cdebite-github-image` | n/a | Docker Hub token (GitHub secret) |
| GitHub Actions, dbt PR builds | OIDC token, role `cdebite-github-dbt` (no AWS permissions at all) | `CI_DBT` | None |
| The Airflow server | Instance role `cdebite-airflow-host` | `AIRFLOW_HOST` (IP locked) | None |
| Snowflake, reading landing | Role `cdebite-snowflake-landing`, only with my external ID | n/a | None |

**Workload identity federation**, in plain words: instead of a password, the client signs a
small request with its AWS credentials. Snowflake checks the signature with AWS, sees which AWS
role signed it, and logs in the one Snowflake user mapped to that role. Nothing to leak, and
nothing to rotate. ([Snowflake docs](https://docs.snowflake.com/en/user-guide/workload-identity-federation))

## AWS roles

<img src="diagrams/png/aws_roles.png" alt="Every AWS role and who may use it" width="100%">

<sub>Source: [aws_roles.mmd](diagrams/src/aws_roles.mmd)</sub>

| Role | Can | Can't |
|---|---|---|
| `cdebite-github-plan` | Read everything Terraform needs to plan, read state | Read data files, SSM parameters or secrets; change anything |
| `cdebite-github-apply` | Create and change the resources of the CI-applied stacks, each through its own policy | Change CI's own roles or boundaries, create users or access keys, delete the state bucket, leave Frankfurt |
| `cdebite-github-image` | Push to the `cdebite-airflow` ECR repository | Anything else; only runs from `main` |
| `cdebite-github-dbt` | Nothing in AWS; Snowflake uses it only as an identity | Everything |
| `cdebite-airflow-host` | Pull the image, attach the Airflow volume, add and read landing files, write `airflow/` in the ops bucket, read its 6 secrets | Delete anything in landing, read other secrets, touch IAM |
| `cdebite-snowflake-landing` | List and read landing, decrypt for landing only | Write or delete anything |

Limits stack up in three layers: the role's own policy, the permissions boundary
(`cdebite-ci-boundary` for CI roles, `cdebite-workload-boundary` for workload roles), and the
bucket and key policies, which refuse the server's role outside my network and refuse landing
deletes from anyone but my admin role. Details: [infra/modules/iam](../infra/modules/iam/README.md) and
[infra/README.md](../infra/README.md#how-changes-reach-aws).

## Snowflake roles

<img src="diagrams/png/snowflake_layout.png" alt="Snowflake databases, roles and users" width="100%">

| Role | Can | Can't |
|---|---|---|
| `LOADER` | Read the landing stage, write bronze and audit | Read or write silver, gold, dev or CI |
| `TRANSFORMER` | Read bronze and audit, build silver and gold, build my dev schemas | Read the stage, write bronze |
| `CI_TRANSFORMER` | Read bronze, audit, silver and gold; build only in `CDEBITE_CI` | Write anything outside `CDEBITE_CI` |
| `REPORTER` | Read gold and audit | Read bronze or silver, write anything |

Schemas use managed access: only Terraform grants access, so a stray `GRANT` can't widen it.
Details: [infra/snowflake](../infra/snowflake/README.md).

## Encryption

| Data | Encrypted with |
|---|---|
| Landing and ops buckets, the server's data volume, Parameter Store secrets | My KMS key `alias/cdebite-data` |
| Terraform state | My KMS key `alias/cdebite-tfstate` |
| The server's root disk | AWS's EBS key (nothing on it needs to survive) |
| Everything in transit | TLS; bucket policies refuse plain HTTP |

Each role may use the data key only through one service and only for the named buckets or
parameters, so a role that can read one secret can't decrypt another.

## Guardrails across the account

- S3 public access is blocked for the whole account.
- New EBS volumes are always encrypted.
- IAM Access Analyzer flags anything shared outside the account.
- Pre-commit and CI run gitleaks on every commit and on the whole history.
- Checkov checks every Terraform file, workflow and Dockerfile; every skip carries a reason.
- Dependabot alerts on known vulnerable dependencies.

## Reviewing it

- IAM Access Analyzer (console) lists anything shared outside the account. The expected ones are GitHub's OIDC provider and Snowflake's landing role.
- Checkov runs on every pull request, and each skip in the code carries its reason.
- CI plans `infra/ci` and `infra/aws` on every pull request and every Monday, so a role changed by hand shows up as drift.

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `aws` commands: "token has expired" | SSO session ended (4 hours) | `aws sts get-caller-identity` | `aws sso login`; also `unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN` if old keys are exported |
| Snowflake 394725 "Unable to find an associated Snowflake user" | The user's workload identity names a role ARN with a path | `SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER ...` | Register the role ARN without its `/cdebite/` path |
| A task fails with "AccessDenied" on SSM | The secret isn't in the role's list, or wasn't encrypted with my key | The `AccessDenied` message names the parameter | Re-save it with `scripts/encrypt-secrets-with-data-key.sh` |
| CI apply: "AccessDenied" creating a resource | The stack's CI policy doesn't cover it | The failing action in the apply log | Add it to that stack's policy in `infra/ci` and apply from my laptop first |

## Docs

- GitHub OIDC with AWS: https://docs.github.com/en/actions/security-for-github-actions/security-hardening-your-deployments/configuring-openid-connect-in-amazon-web-services
- IAM permissions boundaries: https://docs.aws.amazon.com/IAM/latest/UserGuide/access_policies_boundaries.html
- Snowflake workload identity federation: https://docs.snowflake.com/en/user-guide/workload-identity-federation
- KMS encryption context: https://docs.aws.amazon.com/kms/latest/developerguide/encrypt_context.html
