# infra/modules/storage

**In one sentence:** Everything that holds data and outlives the runtime switch: my data key, the landing and ops buckets, the image registry and the server's data disk.

<p align="center"><img src="../../../docs/diagrams/png/storage_and_keys.png" alt="Buckets, disk, registry, secrets and the one key" width="100%"></p>

How to read it:

- Solid arrows: the KMS key encrypts each store.
- Dashed arrows: what each role may touch, and how.

Switching the runtime off leaves all of it in place.

## Files

| File | What's in it |
|---|---|
| `main.tf` | Shared names: my admin role, the server's role, the random suffix |
| `kms.tf` | The key, its policy and its alias |
| `buckets.tf` | Calls [`private_bucket`](../private_bucket/README.md) twice: landing and ops |
| `ecr.tf` | The image registry and its clean-up rules |
| `volumes.tf` | The server's data disk |
| `variables.tf`, `outputs.tf`, `versions.tf` | Eight inputs, eleven outputs, provider versions |

## Everything in state

20 resources: the 6 below, and 7 for each bucket. In state each address starts with `module.storage.`

| Address | Real name | Settings |
|---|---|---|
| `random_id.suffix` | 8 characters | Shared by both bucket names, so they're unique without showing my account ID |
| `aws_kms_key.data` | A key of my own | Yearly rotation, and a 30-day wait before a deletion is final |
| `aws_kms_alias.data` | `alias/cdebite-data` | The name I and the scripts use for it |
| `aws_ecr_repository.airflow` | `cdebite-airflow` | A tag can never be moved to another image. Basic security scan on every push |
| `aws_ecr_lifecycle_policy.airflow` | | Untagged images go after 1 day, and only the 20 newest are kept |
| `aws_ebs_volume.data["airflow"]` | `cdebite-airflow-postgres` | 10 GiB gp3, encrypted with my key, `prevent_destroy`, and a final snapshot if it's ever destroyed |
| `module.landing_bucket` (7) | `cdebite-landing-<suffix>` | Raw source files exactly as dlt wrote them. Current files never expire; overwritten or deleted versions stay 90 days |
| `module.ops_bucket` (7) | `cdebite-ops-<suffix>` | Database backups under `airflow/`. Files go after 30 days, old versions after 7 |

The 7 per bucket are listed in [`private_bucket`](../private_bucket/README.md#everything-in-state).

## The two buckets, compared

| | Landing | Ops |
|---|---|---|
| Holds | Every file every source ever sent | Copies of Airflow's own database |
| If I lost it | I couldn't rebuild bronze the way it was | I'd make a new backup |
| Files expire | Never | After 30 days |
| Who can delete a file | Only my admin role | My admin role. Normally only the clean-up rule does |
| Who reads it | The server, and Snowflake's landing role | The server, only under `airflow/` |

Both buckets come from `modules/private_bucket`, so they share every guard:

- Default encryption with my key and S3 Bucket Keys (one data key per bucket, far fewer KMS calls).
- Versioning on, ACLs off (`BucketOwnerEnforced`), public access blocked.
- Bucket policy: TLS only; uploads that ask for another encryption type or key are refused; the host roles are refused unless the request comes through my VPC's S3 gateway endpoint; only my admin role can delete object versions or change versioning.
- Landing adds one more statement: nobody but my admin role can delete a file. The Airflow host has no delete permission in its own role either, so it takes two mistakes to lose a landing file, and versioning would still keep it.

## The key

Two things decide who can use the key, and both have to say yes:

1. **The key's own policy.** It hands the decision to IAM, then refuses three things to everyone but my admin role and the account root: scheduling its deletion, disabling it, and switching off rotation.
2. **The role's policy**, in [`iam`](../iam/README.md) and [`infra/ci`](../../ci/README.md), which says through which service and for which files or parameters.

Losing this key would make every landing file, backup, secret and the data disk unreadable for good. That's why CI can create it but not delete it, and why a deletion takes 30 days.

## Why one key for everything

- One customer managed key costs 1 USD a month; one per purpose would triple that for little gain at this size.
- Each role is still limited to its own data. The roles in `infra/modules/iam` can use the key only through one service (`kms:ViaService`) and only for named buckets or parameters (`kms:EncryptionContext`). S3 puts the bucket's ARN in the context, and SSM puts the parameter's ARN.
- With the AWS managed keys (`aws/s3`, `aws/ssm`, `aws/ebs`) anyone in the account who can call the service can decrypt. A customer managed key adds a second permission check that I control.

## The image registry

- CI pushes each release under the first 12 characters of its commit, and a tag can't be reused. The same tag always means the same image.
- One release is more than one image to ECR: one for each kind of processor, and an index that ties them together. They all count towards the 20, so ECR keeps fewer than 20 releases. The server's plan checks that its release is still there.
- It isn't encrypted with my key, because the same image is public on Docker Hub.

## Why the data disk lives here

The Airflow host runs as an Auto Scaling group of one on a Spot instance, so the instance can be replaced at any time. The Postgres data sits on its own volume in the host's Availability Zone. At boot, the host finds the volume by Name tag and attaches it. The volume has `prevent_destroy`, and `final_snapshot = true` keeps a snapshot if I ever destroy it from my laptop.

## Secrets

The secret values are not in Terraform (state would hold them in plain text). I set them by hand as SSM SecureStrings on this key: `aws ssm put-parameter --overwrite --type SecureString --key-id alias/cdebite-data`. Which role reads which parameter is in `infra/modules/iam`.

## Cost (Frankfurt list prices)

| Item | Price | Monthly |
|---|---|---|
| KMS key | 1 USD per key per month (the first two yearly rotations add 1 USD each) | 1.00 USD |
| KMS requests | 0.03 USD per 10,000, first 20,000 a month free | about 0 |
| EBS gp3 | 0.0952 USD per GB-month, 10 GiB | 0.95 USD |
| S3 Standard | 0.0245 USD per GB-month | cents |
| ECR storage | 0.10 USD per GB-month | about 0.10 to 0.20 USD |

All of it is always on, runtime on or off: about 2.10 USD a month.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `network` | The `network` module's outputs | The S3 endpoint and the zone |
| `landing_noncurrent_days` | `90` | How long an old version of a landing file stays |
| `ops_retention_days` | `30` | How long a backup stays |
| `volumes` | One: `airflow`, 10 GiB | The data disks. The host finds one by its name |
| `ecr_repository_name` | `cdebite-airflow` | Must match `infra/ci` |
| `host_role_names` | `cdebite-airflow-host` | Whose S3 requests must come through my endpoint |
| `workload_role_path` | `/cdebite/` | Must match `iam` |
| `admin_role_pattern` | My Identity Center admin role | The only role that may delete history or disable the key |

| Output | Read by |
|---|---|
| `data_key_arn`, `landing_bucket_arn`, `ops_bucket_arn`, `ecr_repository_arn` | `iam`, to name exactly these in its policies |
| `landing_bucket` | `host` and `infra/snowflake` |
| `ops_bucket`, `ecr_repository_url`, `volume_names` | `host` |
| `data_key_alias`, `volume_ids`, `availability_zone` | Me, when I check something |

## What CI may change

The apply role's `stack-storage` policy can create and change everything here but delete none of it: no key deletion, no bucket, repository or volume deletion. The key and bucket policies refuse those actions on their own as well.

## Proving it

CI plans `infra/aws` on every pull request and every Monday. A plan with no changes means AWS still matches this code.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/modules/network](../network/README.md) | The S3 endpoint for bucket policies |
| Read by | [infra/modules/iam](../iam/README.md) | Bucket, key and volume ARNs for role policies |
| Read by | [infra/snowflake](../../snowflake/README.md), [infra/modules/host](../host/README.md) | Landing bucket, ECR, volume |
| Written by | [pipeline/extract/](../../../pipeline/extract/README.md), the server's backups | Landing files, `pg_dump` files |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `AccessDenied` on a bucket from the server | Not through the S3 endpoint, or wrong prefix | The `AccessDenied` message names the bucket and action | Check routes and the role's prefixes |
| `KMS AccessDenied` | The role may use the key only through S3/SSM/EC2 and only for its own resources | The error names the key and context | Add the resource to the role's policy in `infra/modules/iam` |
| Can't delete a landing file | On purpose | Bucket policy | Only my admin role can, and versioning keeps it 90 days anyway |
| Volume won't attach | The server isn't in `eu-central-1a`, or lacks `Component=airflow` | `bash scripts/airflow-host.sh status` | Keep the server in subnet a with the tag |
