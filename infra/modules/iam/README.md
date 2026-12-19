# infra/modules/iam

**In one sentence:** The two roles my workloads run as, each allowed its own job and refused everything else.

<p align="center"><img src="../../../docs/diagrams/png/aws_roles.png" alt="Every AWS role and who may use it" width="100%"></p>

<sub>Still picture: [PNG](../../../docs/diagrams/png/aws_roles.png) · Source: [aws_roles.mmd](../../../docs/diagrams/src/aws_roles.mmd) · [How to read my diagrams](../../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Left: who uses each role. Orange box: the two workload roles here, capped by `cdebite-workload-boundary`. Purple box: the CI roles from [infra/ci](../../ci/README.md).

| Role | Used by | Can | Can't |
|---|---|---|---|
| `cdebite-airflow-host` | Airflow EC2 host (instance profile of the same name), including the dlt extracts that run inside the Airflow image | Pull `cdebite-airflow` from ECR; attach a volume tagged `Component=airflow`; add files to landing and read them back (put, get, finish and abort uploads, list); read and write `airflow/` in the ops bucket; read the Slack webhook and the Supabase, Google and bootcamp secrets | Delete anything in landing or its history, touch the ops bucket outside `airflow/`, read any other secret, manage IAM |
| `cdebite-snowflake-landing` | Snowflake storage integration | List and read landing; decrypt through S3 for landing only | Write or delete anything, read the ops bucket, decrypt secrets |

The Airflow host role is also the identity Snowflake trusts for workload identity federation, so Airflow signs in to Snowflake without any password or key.

## The bootcamp source bucket

The bootcamp's S3 bucket is in another AWS account and its bucket policy doesn't trust mine, so no IAM grant here could open it. dlt reads it with the bootcamp access key from `bootcamp/aws_access_key_id` and `bootcamp/aws_secret_access_key`. The request still leaves through my S3 gateway endpoint, which has no endpoint policy, so it never touches the NAT gateway.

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

- The external ID is generated here (`random_uuid`) and given to Snowflake as `STORAGE_AWS_EXTERNAL_ID`, so recreating the integration doesn't change the trust policy.
- The role trusts only Snowflake's AWS user for my account (`snowflake_iam_user_arn` in `infra/aws/terraform.tfvars`), and only with my external ID. Snowflake creates that user once per account, so the value stays the same when the integration is recreated. Before it was set, the role trusted only my own account.
- `infra/snowflake` outputs the value as `storage_aws_iam_user_arn` (the same as `STORAGE_AWS_IAM_USER_ARN` in `DESC INTEGRATION`).

```bash
terraform output snowflake_role_arn
terraform output -raw snowflake_external_id
```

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
| Task: `AccessDenied` reading a secret | Secret not in the host role's list, or not on my data key | `aws iam get-role-policy --role-name cdebite-airflow-host --policy-name airflow-host` | Add it here; re-save it with `scripts/encrypt-secrets-with-data-key.sh` |
| Snowflake can't read landing | Trust policy has the wrong Snowflake user or external ID | `terraform output`, then `DESC INTEGRATION` in Snowflake | Update `snowflake_iam_user_arn` and apply |
| IAM simulator says explicitDeny for everything | Missing `aws:RequestedRegion` or `aws:PrincipalArn` context | The check script passes them | Use the check script rather than the console simulator |
