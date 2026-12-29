# infra/snowflake

**In one sentence:** My Snowflake account as code: one warehouse, the databases for each layer, a role per job, keyless users, and the integration that reads my landing bucket.

<p align="center"><img src="../../docs/diagrams/png/snowflake_layout.png" alt="Databases, roles, users and the warehouse" width="100%"></p>

<p align="center"><img src="../../docs/diagrams/gif/allowlists.gif" alt="Snowflake accepts my pipeline only from my fixed IP" width="80%"></p>

How to read it:

- First picture: users (purple) take on roles (white), roles reach databases (light blue). Every user is keyless.
- Second: the server's user is refused from any IP but my Elastic IP.

My Snowflake account runs on AWS in eu-central-1, the same region as everything else.

## Files

| File | What's in it |
|---|---|
| `backend.tf` | This root's state key, `snowflake/terraform.tfstate` |
| `providers.tf` | Versions, and how Terraform signs in to Snowflake |
| `main.tf` | Reads the `aws` root's outputs |
| `warehouse.tf` | The one warehouse |
| `databases.tf` | Five databases and six schemas |
| `roles.tf` | Four roles and every grant, written as tables at the top and turned into resources below |
| `users.tf` | The server's user with its network rule, and the pull request user |
| `integration.tf`, `stage.tf`, `file_format.tf` | How Snowflake reaches my landing bucket and reads Parquet |
| `variables.tf`, `terraform.tfvars`, `outputs.tf` | Eight inputs, eight outputs. The tfvars holds my account's name |
| `bootstrap/bootstrap.sql` | What only Snowflake's top admin can do, run once |
| `bootstrap/render-bootstrap.sh` | Fills my role ARNs into that file |

## What's here

| Object | Name | Settings |
|---|---|---|
| Warehouse | `CDEBITE_WH` | X-Small, suspends after 60 idle seconds, resumes on demand, starts suspended, statements cancelled after 1 hour or 10 minutes in the queue |
| Databases | `CDEBITE_RAW`, `CDEBITE_PROD` | Permanent, 1 day of Time Travel, PUBLIC schema dropped |
| Databases | `CDEBITE_DEV`, `CDEBITE_CI` | Transient (no Fail-safe, no Time Travel): dbt builds here are throwaway |
| Database | `CDEBITE_ADMIN` | Holds the `NETWORK` schema with network rules |
| Schemas | `RAW.LANDING`, `RAW.BRONZE`, `RAW.AUDIT` (holds the records of runs before I simplified the pipeline; nothing writes there now), `PROD.SILVER`, `PROD.GOLD`, `ADMIN.NETWORK` | Managed access: only `TERRAFORM` grants access to objects inside |
| Roles | `LOADER`, `TRANSFORMER`, `CI_TRANSFORMER`, `REPORTER` | See below; all roll up to `SYSADMIN` |
| Service user | `AIRFLOW_HOST` | Workload identity (AWS role `cdebite-airflow-host`), roles `LOADER` and `TRANSFORMER`, default `TRANSFORMER`, no secondary roles, network policy `AIRFLOW_HOST_ONLY` |
| Service user | `CI_DBT` | Workload identity (AWS role `cdebite-github-dbt`, pull requests only), role `CI_TRANSFORMER`, no secondary roles, no network policy (GitHub's addresses change) |
| Network policy | `AIRFLOW_HOST_ONLY` | Allows only rule `CDEBITE_ADMIN.NETWORK.AIRFLOW_EGRESS_IP` (my NAT gateway's Elastic IP, read from the `aws` root) |
| Storage integration | `CDEBITE_LANDING_S3` | Role `cdebite-snowflake-landing`, my external ID from the `iam` module, allowed location: the landing bucket only |
| File format | `CDEBITE_RAW.LANDING.PARQUET_FILES` | Parquet with logical types on, used by the bronze loader (`pipeline/load.py`) for INFER_SCHEMA and COPY INTO; only `LOADER` may use it |

## Everything in state

73 resources. 50 of them are grants, because each one is a single line of permission.

| Address | How many | What it is |
|---|---|---|
| `snowflake_warehouse.main` | 1 | `CDEBITE_WH`, the compute |
| `snowflake_database.this["RAW"]` and `PROD`, `DEV`, `CI`, `ADMIN` | 5 | The databases, named `CDEBITE_<key>` |
| `snowflake_schema.this["RAW_LANDING"]` and `RAW_BRONZE`, `RAW_AUDIT`, `PROD_SILVER`, `PROD_GOLD`, `ADMIN_NETWORK` | 6 | The schemas. dbt makes the others it needs itself |
| `snowflake_account_role.this["LOADER"]` and `TRANSFORMER`, `CI_TRANSFORMER`, `REPORTER` | 4 | One role per job |
| `snowflake_grant_account_role.to_sysadmin["<role>"]` | 4 | Each role rolls up to `SYSADMIN`, so an admin can see everything |
| `snowflake_grant_privileges_to_account_role.warehouse["<role>"]` | 4 | May use the warehouse |
| `snowflake_grant_privileges_to_account_role.database["<role>/<database>"]` | 9 | May open the database, and for dbt's roles create schemas in it |
| `snowflake_grant_privileges_to_account_role.schema["<role>/<schema>"]` | 13 | May open the schema, and create tables where it builds |
| `snowflake_grant_privileges_to_account_role.future_reads["<role>/<schema>/<type>"]` | 10 | May read every table or view that appears there later |
| `snowflake_grant_privileges_to_account_role.existing_reads["CI_TRANSFORMER/<schema>/<type>"]` | 5 | The same for what was already there when that role was added |
| `snowflake_grant_privileges_to_account_role.loader_stage`, `snowflake_grant_privileges_to_account_role.loader_file_format` | 2 | `LOADER` may use the stage and the file format |
| `snowflake_storage_integration_aws.landing` | 1 | `CDEBITE_LANDING_S3`: which AWS role Snowflake borrows, and which bucket it may open |
| `snowflake_stage_external_s3.landing` | 1 | `LANDING_FILES`: the landing bucket, seen from inside Snowflake |
| `snowflake_file_format_parquet.landing` | 1 | `PARQUET_FILES`: how to read the files |
| `snowflake_network_rule.airflow_egress`, `snowflake_network_policy.airflow_host` | 2 | My Elastic IP, and the policy that allows only it |
| `snowflake_service_user.airflow_host`, `snowflake_service_user.ci_dbt` | 2 | `AIRFLOW_HOST` and `CI_DBT` |
| `snowflake_grant_account_role.airflow_host["LOADER"]` and `["TRANSFORMER"]`, `snowflake_grant_account_role.ci_dbt` | 3 | Which roles those users may take on |

The bronze, silver and gold tables aren't here. The pipeline and dbt make them. Terraform makes the places they go and decides who may look.

## Who can do what

| Role | Used by | Can | Can't |
|---|---|---|---|
| `LOADER` | Airflow (loads) | Use the warehouse; read the landing stage and its file format; create tables in `RAW.BRONZE` and `RAW.AUDIT` and write to the tables it owns | Read or write `PROD`, `DEV`, `CI`; create stages or integrations |
| `TRANSFORMER` | Airflow (dbt), me while developing | Use the warehouse; read every table in `RAW.BRONZE` and `RAW.AUDIT`; create tables and views in `PROD.SILVER` and `PROD.GOLD`; create schemas in `PROD` and `DEV` | Read the landing stage; write bronze or audit; build in `CI` |
| `CI_TRANSFORMER` | Pull request dbt builds (GitHub Actions) | Use the warehouse; read every table in `RAW.BRONZE`, `RAW.AUDIT` and `PROD.SILVER`, every table and view in `PROD.GOLD`; create schemas in `CI` | Write anything outside `CI`: unreviewed code never touches bronze, production or my dev schemas |
| `REPORTER` | Analysts and reporting tools (read only) | Use the warehouse; read every table and view in `PROD.GOLD` and every table in `RAW.AUDIT` | Read bronze or silver; write anything |

Read grants are future grants, so each new table gets them the moment it's created, whoever creates it. `CI_TRANSFORMER` came after its tables, so it also gets SELECT on the ones that already existed.

Managed access schemas mean the role that creates a table (LOADER or dbt's TRANSFORMER) owns it but can't share it. Every grant comes from this folder, so access can't drift through ad hoc `GRANT` statements, and the `TERRAFORM` role doesn't need the account-wide `MANAGE GRANTS` privilege.

## One sign-in, followed

How a load task on the server becomes the role `LOADER`, with no password anywhere:

1. The task asks AWS who it is. The server's own role, `cdebite-airflow-host`, signs that request.
2. The Snowflake connector sends the signed request to Snowflake as the user `AIRFLOW_HOST`.
3. Snowflake checks where it came from. `AIRFLOW_HOST_ONLY` allows one address, my Elastic IP.
4. Snowflake checks the signature and compares the AWS role with the one saved on the user. They match.
5. The loader asked for the role `LOADER`, so the session runs as that. Secondary roles are off, so it has that one role's permissions and not `TRANSFORMER`'s as well.

The same credentials used from anywhere else stop at step 3.

## How to add a permission

The top of `roles.tf` has three tables: `database_grants`, `schema_grants` and `future_reads`. To let `REPORTER` read silver, I'd add `PROD_SILVER = ["USAGE"]` under its `schema_grants` and `PROD_SILVER = ["TABLES"]` under its `future_reads`. The plan then shows exactly two new grants.

Future grants cover only tables made after them. The silver tables already exist, so I'd also need a grant on those, the way `existing_reads` does for `CI_TRANSFORMER`.

## How Terraform signs in

No Snowflake password, key pair or token exists anywhere. Snowflake's workload identity federation accepts a login signed by an AWS role and maps that role to one Snowflake user:

| Where | AWS role | Snowflake user |
|---|---|---|
| CI plan (PRs, `main`, weekly drift check) | `cdebite-github-plan` | `CI_TERRAFORM_PLAN` |
| CI apply (after my approval) | `cdebite-github-apply` | `CI_TERRAFORM_APPLY` |
| My laptop | my Identity Center admin role | `LAPTOP_ADMIN` |
| Pull request dbt builds (not Terraform) | `cdebite-github-dbt` | `CI_DBT` |

The provider reads the user from `SNOWFLAKE_USER`; the workflow sets it per job. On my laptop:

```bash
aws sso login
export SNOWFLAKE_USER=LAPTOP_ADMIN
cd infra/snowflake
terraform init -backend-config=../backend.hcl
terraform plan
```

GitHub's runner addresses change all the time, so the CI users aren't IP restricted. They have nothing to steal: the only way in is an AWS role that only GitHub Actions in my repo can assume.

The plan user uses the same `TERRAFORM` role as the apply user. Snowflake has no role that can read every object's settings without also being able to change them, so a read-only plan isn't possible here. Only branches in my own repo get an OIDC token, and every change to `main` still waits for my approval.

## What's outside Terraform, and why

`bootstrap/bootstrap.sql`, run once as ACCOUNTADMIN in Snowsight, creates:

- The `TERRAFORM` role with `CREATE DATABASE`, `CREATE WAREHOUSE`, `CREATE ROLE`, `CREATE USER`, `CREATE INTEGRATION` and `CREATE NETWORK POLICY` on the account. Not ACCOUNTADMIN, SECURITYADMIN or SYSADMIN.
- The three users above. Terraform can't create or change the users it signs in as, the same rule as `infra/ci` for AWS.
- The `CDEBITE_MONTHLY` resource monitor on the whole account: emails at 50 and 75 percent, suspend at 90, suspend immediately at 100. Only ACCOUNTADMIN can create or assign resource monitors.

```bash
bash infra/snowflake/bootstrap/render-bootstrap.sh 30 | clip.exe   # fills in my role ARNs, then paste into Snowsight
```

## The landing trust, in order

1. This stack creates the integration with the role ARN and external ID from `infra/modules/iam`.
2. `terraform output storage_aws_iam_user_arn` shows the AWS user Snowflake made for my account.
3. That value goes into `snowflake_iam_user_arn` in `infra/aws/terraform.tfvars`, so the landing role trusts only that user, and only with my external ID.
4. The stage over landing is created after that, and `LIST @CDEBITE_RAW.LANDING.LANDING_FILES` works.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `snowflake_organization_name`, `snowflake_account_name` | In `terraform.tfvars` | Which Snowflake account. Not secret: it's in every Snowflake URL |
| `warehouse_size` | `XSMALL` | 1 credit for each hour it runs |
| `warehouse_auto_suspend_seconds` | `60` | How soon it sleeps |
| `statement_timeout_seconds` | `3600` | When a runaway query is cancelled |
| `ci_dbt_role_name` | `cdebite-github-dbt` | Must match `dbt_role_name` in `infra/ci` |
| `state_bucket`, `region` | The bucket in `../backend.hcl`, Frankfurt | Where it reads the `aws` root's outputs |

| Output | Used for |
|---|---|
| `storage_aws_iam_user_arn` | Goes into `infra/aws/terraform.tfvars` |
| `warehouse`, `databases`, `roles`, `airflow_user`, `ci_dbt_user`, `storage_integration`, `landing_stage` | Names, when I check something |

## Cost

Nothing here runs all the time. The warehouse bills per second while it's running (60 seconds minimum each time it wakes up), and storage is cents for this data volume. The resource monitor caps the month.

## Proving it

CI plans this root on every pull request and every Monday. A plan with no changes means Snowflake still matches this code.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/modules/network](../modules/network/README.md) | The Elastic IP for the network rule |
| Reads | [infra/modules/storage](../modules/storage/README.md), [infra/modules/iam](../modules/iam/README.md) | Landing bucket, landing role, external ID |
| Used by | [pipeline/load.py](../../pipeline/README.md#loadpy) | `LOADER`, the stage, the file format |
| Used by | [dbt/](../../dbt/README.md) | `TRANSFORMER`, `CI_TRANSFORMER` |
| Used by | Analysts and reporting tools | `REPORTER` |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| 394725 Unable to find an associated Snowflake user | The AWS role ARN was registered with its path | `SHOW USER WORKLOAD IDENTITY AUTHENTICATION METHODS FOR USER <user>` | Register `arn:aws:iam::<acct>:role/<name>` without `/cdebite/` |
| Network policy refuses `AIRFLOW_HOST` | Sign-in came from another IP | `select * from table(information_schema.login_history())` | See [networking](../../docs/networking.md#when-it-breaks) |
| Warehouse suspended mid-month | Resource monitor hit its quota | `SHOW RESOURCE MONITORS` | Raise the quota in `bootstrap.sql` (ACCOUNTADMIN) or wait for the month |
| Grant missing on a new table | Future grants only cover new objects in managed schemas from this stack | `SHOW GRANTS ON TABLE ...` | Re-apply this stack |
| CI plan fails to sign in | CI user's role mapping changed | Plan log | Re-run `infra/snowflake/bootstrap/render-bootstrap.sh` and fix in Snowsight |
