# infra/snowflake

**In one sentence:** My Snowflake account as code: one warehouse, the databases for each layer, a role per job, keyless users, and the integration that reads my landing bucket.

<p align="center"><img src="../../docs/diagrams/png/snowflake_layout.png" alt="Databases, roles, users and the warehouse" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/snowflake_layout.png) · Source: [snowflake_layout.mmd](../../docs/diagrams/src/snowflake_layout.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

<p align="center"><img src="../../docs/diagrams/gif/allowlists.gif" alt="Snowflake accepts my pipeline only from my fixed IP" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/allowlists.png) · Source: [allowlists.mmd](../../docs/diagrams/src/allowlists.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- First picture: users (purple) take on roles (white), roles reach databases (light blue). Every user is keyless.
- Second: the server's user is refused from any IP but my Elastic IP.

My Snowflake account runs on AWS in eu-central-1, the same region as everything else.

## What's here

| Object | Name | Settings |
|---|---|---|
| Warehouse | `CDEBITE_WH` | X-Small, suspends after 60 idle seconds, resumes on demand, starts suspended, statements cancelled after 1 hour or 10 minutes in the queue |
| Databases | `CDEBITE_RAW`, `CDEBITE_PROD` | Permanent, 1 day of Time Travel, PUBLIC schema dropped |
| Databases | `CDEBITE_DEV`, `CDEBITE_CI` | Transient (no Fail-safe, no Time Travel): dbt builds here are throwaway |
| Database | `CDEBITE_ADMIN` | Holds the `NETWORK` schema with network rules |
| Schemas | `RAW.LANDING`, `RAW.BRONZE`, `RAW.AUDIT`, `PROD.SILVER`, `PROD.GOLD`, `ADMIN.NETWORK` | Managed access: only `TERRAFORM` grants access to objects inside |
| Roles | `LOADER`, `TRANSFORMER`, `CI_TRANSFORMER`, `REPORTER` | See below; all roll up to `SYSADMIN` |
| Service user | `AIRFLOW_HOST` | Workload identity (AWS role `cdebite-airflow-host`), roles `LOADER` and `TRANSFORMER`, default `TRANSFORMER`, no secondary roles, network policy `AIRFLOW_HOST_ONLY` |
| Service user | `CI_DBT` | Workload identity (AWS role `cdebite-github-dbt`, pull requests only), role `CI_TRANSFORMER`, no secondary roles, no network policy (GitHub's addresses change) |
| Network policy | `AIRFLOW_HOST_ONLY` | Allows only rule `CDEBITE_ADMIN.NETWORK.AIRFLOW_EGRESS_IP` (my NAT gateway's Elastic IP, read from the network stack) |
| Storage integration | `CDEBITE_LANDING_S3` | Role `cdebite-snowflake-landing`, my external ID from the iam stack, allowed location: the landing bucket only |
| File format | `CDEBITE_RAW.LANDING.PARQUET_FILES` | Parquet with logical types on, used by the bronze loader (`pipeline/load/`) for INFER_SCHEMA and COPY INTO; only `LOADER` may use it |

## Who can do what

| Role | Used by | Can | Can't |
|---|---|---|---|
| `LOADER` | Airflow (loads) | Use the warehouse; read the landing stage and its file format; create tables in `RAW.BRONZE` and `RAW.AUDIT` and write to the tables it owns | Read or write `PROD`, `DEV`, `CI`; create stages or integrations |
| `TRANSFORMER` | Airflow (dbt), me while developing | Use the warehouse; read every table in `RAW.BRONZE` and `RAW.AUDIT`; create tables and views in `PROD.SILVER` and `PROD.GOLD`; create schemas in `PROD` and `DEV` | Read the landing stage; write bronze or audit; build in `CI` |
| `CI_TRANSFORMER` | Pull request dbt builds (GitHub Actions) | Use the warehouse; read every table in `RAW.BRONZE`, `RAW.AUDIT` and `PROD.SILVER`, every table and view in `PROD.GOLD`; create schemas in `CI` | Write anything outside `CI`: unreviewed code never touches bronze, production or my dev schemas |
| `REPORTER` | Analysts and reporting tools (read only) | Use the warehouse; read every table and view in `PROD.GOLD` and every table in `RAW.AUDIT` | Read bronze or silver; write anything |

Read grants are future grants, so each new table gets them the moment it's created, whoever creates it. `CI_TRANSFORMER` came after its tables, so it also gets SELECT on the ones that already existed.

Managed access schemas mean the role that creates a table (LOADER or dbt's TRANSFORMER) owns it but can't share it. Every grant comes from this folder, so access can't drift through ad hoc `GRANT` statements, and the `TERRAFORM` role doesn't need the account-wide `MANAGE GRANTS` privilege.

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

## Cost

Nothing here runs all the time. The warehouse bills per second while it's running (60 seconds minimum each time it wakes up), and storage is cents for this data volume. The resource monitor caps the month.

## Proving it

CI plans this root on every pull request and every Monday. A plan with no changes means Snowflake still matches this code.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/modules/network](../modules/network/README.md) | The Elastic IP for the network rule |
| Reads | [infra/modules/storage](../modules/storage/README.md), [infra/modules/iam](../modules/iam/README.md) | Landing bucket, landing role, external ID |
| Used by | [pipeline/load/](../../pipeline/load/README.md) | `LOADER`, the stage, the file format |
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
