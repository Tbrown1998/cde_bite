# infra/modules/iam

**In one sentence:** The two roles my workloads run as, each allowed its own job and refused everything else.

<p align="center"><img src="../../../docs/diagrams/png/aws_roles.png" alt="Every AWS role and who may use it" width="100%"></p>

How to read it:

- Left: who uses each role. Orange box: the two workload roles here, capped by `cdebite-workload-boundary`. Purple box: the CI roles from [infra/ci](../../ci/README.md).

| Role | Used by | Can | Can't |
|---|---|---|---|
| `cdebite-airflow-host` | Airflow EC2 host (instance profile of the same name), including the dlt extracts that run inside the Airflow image | Pull `cdebite-airflow` from ECR; attach a volume tagged `Component=airflow`; add files to landing and read them back (put, get, finish and abort uploads, list); read and write `airflow/` in the ops bucket; read the Slack webhook and the Supabase, Google and S3 source bucket secrets | Delete anything in landing or its history, touch the ops bucket outside `airflow/`, read any other secret, manage IAM |
| `cdebite-snowflake-landing` | Snowflake storage integration | List and read landing; decrypt through S3 for landing only | Write or delete anything, read the ops bucket, decrypt secrets |

The Airflow host role is also the identity Snowflake trusts for workload identity federation, so Airflow signs in to Snowflake without any password or key.

## Files

| File | What's in it |
|---|---|
| `main.tf` | Shared names, who may use the server's role, and the Session Manager permissions |
| `hosts.tf` | The server's role, its instance profile and what it may do |
| `snowflake.tf` | The role Snowflake uses to read landing |
| `variables.tf`, `outputs.tf`, `versions.tf` | Seven inputs, four outputs, provider versions |

## Everything in state

8 resources. In state each address starts with `module.iam.`

| Address | Real name | Why it exists |
|---|---|---|
| `aws_iam_role.airflow_host` | `cdebite-airflow-host` | The server's identity |
| `aws_iam_instance_profile.airflow_host` | `cdebite-airflow-host` | The wrapper EC2 needs to hand a role to a server |
| `aws_iam_role_policy.airflow_host` | `airflow-host` | Its image, its disk, its backups, its secrets, and the key for them |
| `aws_iam_role_policy.landing_writer` | `landing-writer` | Adding files to landing. Separate, so "no delete here" is easy to see |
| `aws_iam_role_policy.session_manager` | `session-manager` | Lets me reach the server without an open port |
| `aws_iam_role.snowflake` | `cdebite-snowflake-landing` | The identity Snowflake borrows |
| `aws_iam_role_policy.snowflake` | `read-landing` | Reading landing, nothing else |
| `random_uuid.snowflake_external_id` | A random ID | A second check on Snowflake's sign-in (below) |

## The server's role: `cdebite-airflow-host`

**Who can use it.** Only an EC2 server in my account, through the instance profile. AWS hands the server temporary credentials and replaces them by itself, so there's no key on the disk. My pipeline, Airflow and the boot script all sign in this way.

**What it may do.** Each line is one statement in its policies:

| Statement | Allows | On | Why |
|---|---|---|---|
| `EcrLogin` | Get a registry sign-in | Everything (AWS offers no narrower choice) | Needed before a pull |
| `PullAirflowImage` | Download image layers | The `cdebite-airflow` repository | The release |
| `FindDataVolume` | List disks and servers | Everything (same reason) | The boot script finds the disk by its name |
| `AttachOwnDataVolume` | Attach a disk | Only when the disk and the server are both tagged `Component=airflow` | Airflow's history survives a new server |
| `UseDataKeyForVolume`, `VolumeGrant` | Use my key | Only through EC2 | The disk is encrypted |
| `OwnOpsPrefix`, `ListOwnOpsPrefix` | Read, add and list files | `airflow/` in the ops bucket | Database backups |
| `ReadOwnSecrets` | Read parameters | The six named below | Source passwords and the Slack address |
| `DecryptOwnSecrets` | Use my key | Only through SSM, only for those same six | They're encrypted |
| `EncryptOwnBucketObjects` | Use my key | Only through S3, only for my two buckets | Files are encrypted |
| `AddLandingFiles`, `ListLanding` | Add, read back and list files | The landing bucket | What the extracts do |
| `SsmAgent`, `SessionChannels`, `RunCommandMessages` | The Session Manager agent's own calls | Everything (same reason) | `scripts/airflow-host.sh` |

**The six secrets**, all under `/cdebite/shared/`: `supabase/credentials`, `google/sheets_sa_key`, `google/sheet_ids`, `bootcamp/aws_access_key_id`, `bootcamp/aws_secret_access_key` and `slack/alerts_webhook_url`. A new source means one more line in `airflow_secrets` in `variables.tf`.

**What it can't do.** Delete a file anywhere, read the ops bucket outside `airflow/`, read any other parameter, start or stop servers, or touch IAM.

It's also the identity Snowflake trusts for the user `AIRFLOW_HOST`, so the pipeline signs in to Snowflake without a password too.

## Snowflake's role: `cdebite-snowflake-landing`

**Who can use it.** One AWS user that belongs to Snowflake, and only when it also sends my external ID.

**What it may do.** Three statements: `ReadLandingFiles`, `ListLanding`, and `DecryptLandingFiles` (my key, only through S3, only for the landing bucket). It can't write, delete, or see the ops bucket or a secret.

Snowflake uses this role when a load runs `COPY INTO`: the server only sends the command, and Snowflake fetches the files itself.

## The S3 source bucket

The bucket with the app events and GPS pings is in another AWS account, and its bucket policy doesn't trust mine, so no permission here could open it. dlt reads it with that bucket's own access key, from `bootcamp/aws_access_key_id` and `bootcamp/aws_secret_access_key`. The request still leaves through my S3 gateway endpoint, which has no endpoint policy, so it never touches the NAT gateway.

## How the limits stack up

1. Each role's own inline policy names exact buckets, prefixes, parameters, and the key, with conditions:
   - `kms:ViaService`: the key only works through S3, SSM or EC2, never directly.
   - `kms:EncryptionContext:PARAMETER_ARN`: the host can decrypt only its own parameters, even if `ssm:GetParameter` were widened.
   - `kms:EncryptionContext:aws:s3:arn`: the key only works for the named buckets.
   - `aws:ResourceTag/Component`: the host attaches only the Airflow volume, only to an Airflow instance.
2. The `cdebite-workload-boundary` permissions boundary (from `infra/ci`) caps every role here: read, add and decrypt only, Frankfurt only, no IAM, no deletes.
3. The bucket policies in `infra/modules/storage` refuse the host role outside my VPC and refuse landing deletes from anyone but my admin role.

No AWS managed policies. `AmazonSSMManagedInstanceCore` grants `ssm:GetParameter` on every parameter, so the Session Manager permissions are a copy of it without those two actions.

## The Snowflake trust

An external ID stops a mix-up. Snowflake serves many customers, and without it another customer who knew my role's name could ask Snowflake to use it. The ID ties the role to my integration only.

- The external ID is generated here (`random_uuid`) and given to Snowflake as `STORAGE_AWS_EXTERNAL_ID`, so recreating the integration doesn't change the trust policy.
- The role trusts only Snowflake's AWS user for my account (`snowflake_iam_user_arn` in `infra/aws/terraform.tfvars`), and only with my external ID. Snowflake creates that user once per account, so the value stays the same when the integration is recreated. Before it was set, the role trusted only my own account.
- `infra/snowflake` outputs the value as `storage_aws_iam_user_arn` (the same as `STORAGE_AWS_IAM_USER_ARN` in `DESC INTEGRATION`).

Both values are inside the `iam` output of `infra/aws`, which is marked sensitive, so I ask for it by name:

```bash
cd infra/aws
terraform output -json iam | jq -r '.snowflake_role_arn, .snowflake_external_id'
```

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `storage` | The `storage` module's outputs | The exact key, buckets and repository in the policies |
| `airflow_secrets` | The six above | Which parameters the server may read |
| `ssm_prefix` | `/cdebite/shared` | Where they live |
| `snowflake_iam_user_arn` | From `infra/aws/terraform.tfvars` | Snowflake's AWS user. Empty means only my own account is trusted |
| `workload_role_path` | `/cdebite/` | The path CI may create roles under |
| `workload_boundary_name` | `cdebite-workload-boundary` | The ceiling, from `infra/ci` |
| `region` | `eu-central-1` | Frankfurt |

| Output | Read by |
|---|---|
| `airflow_instance_profile` | `host`, for the launch template |
| `airflow_host_role_arn` | `infra/snowflake`, for the user `AIRFLOW_HOST` |
| `snowflake_role_arn`, `snowflake_external_id` | `infra/snowflake`, for the storage integration |

## What CI may change

The apply role's `stack-iam` policy can create and change roles and instance profiles only under the `/cdebite/` path, and only with the workload boundary attached. The CI boundary also stops CI from removing that boundary and from assuming any workload role, so CI can build a role that reads secrets without ever reading them itself.

## Proving it

CI plans `infra/aws` on every pull request and every Monday. A plan with no changes means AWS still matches this code.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/modules/storage](../storage/README.md) | Bucket, key, volume and ECR ARNs |
| Read by | [infra/snowflake](../../snowflake/README.md) | Landing role ARN and external ID |
| Read by | [infra/modules/host](../host/README.md) | The instance profile |
| Capped by | [infra/ci](../../ci/README.md) | `cdebite-workload-boundary` |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Task: `AccessDenied` reading a secret | Secret not in the host role's list, or not on my data key | `aws iam get-role-policy --role-name cdebite-airflow-host --policy-name airflow-host` | Add it here; save it again with `aws ssm put-parameter --overwrite --type SecureString --key-id alias/cdebite-data` |
| Snowflake can't read landing | Trust policy has the wrong Snowflake user or external ID | `terraform output`, then `DESC INTEGRATION` in Snowflake | Update `snowflake_iam_user_arn` and apply |
| IAM policy simulator says `explicitDeny` for everything | The simulator doesn't know the region, and the boundary refuses any region but Frankfurt | Add `aws:RequestedRegion` = `eu-central-1` to its context | Read the result again with that value set |
