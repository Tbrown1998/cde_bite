# infra/modules/storage

**In one sentence:** Everything that holds data and outlives the runtime switch: the landing and ops buckets, the image registry and the server's data disk.

<p align="center"><img src="../../../docs/diagrams/png/storage.png" alt="Buckets, disk, registry, secrets, and who may touch them" width="55%"></p>

How to read it:

- Arrows: what each role may touch, and how.

Switching the runtime off leaves all of it in place.

## Files

| File | What's in it |
|---|---|
| `main.tf` | Shared names: my admin role, the server's role, the random suffix |
| `buckets.tf` | Calls [`private_bucket`](../private_bucket/README.md) twice: landing and ops |
| `ecr.tf` | The image registry and its clean-up rules |
| `volumes.tf` | The server's data disk |
| `variables.tf`, `outputs.tf`, `versions.tf` | Two inputs, seven outputs, provider versions |

## Everything in state

18 resources: the 4 below, and 7 for each bucket. In state each address starts with `module.storage.`

| Address | Real name | Settings |
|---|---|---|
| `random_id.suffix` | 8 characters | Shared by both bucket names, so they're unique without showing my account ID |
| `aws_ecr_repository.airflow` | `cdebite-airflow` | A tag can never be moved to another image. Basic security scan on every push |
| `aws_ecr_lifecycle_policy.airflow` | | Untagged images go after 1 day, and only the 20 newest are kept |
| `aws_ebs_volume.airflow` | `cdebite-airflow-postgres` | 10 GiB gp3, encrypted, `prevent_destroy`, and a final snapshot if it's ever destroyed |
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

- S3 encrypts every new file with its own key.
- Versioning on, ACLs off (`BucketOwnerEnforced`), public access blocked.
- Bucket policy: TLS only; the host roles are refused unless the request comes through my VPC's S3 gateway endpoint; only my admin role can delete object versions or change versioning.
- Landing adds one more statement: nobody but my admin role can delete a file. The Airflow host has no delete permission in its own role either, so it takes two mistakes to lose a landing file, and versioning would still keep it.

## Encryption

AWS encrypts all of it with its own keys: S3 for the files, `aws/ssm` for the secrets, `aws/ebs` for the disk. They're free, and there's nothing to manage or lose.

Who can read a file or a secret is decided by each role's permissions in [`iam`](../iam/README.md), which name the exact buckets and parameters.

## The image registry

- CI pushes each release under the first 12 characters of its commit, and a tag can't be reused. The same tag always means the same image.
- One release is more than one image to ECR: one for each kind of processor, and an index that ties them together. They all count towards the 20, so ECR keeps fewer than 20 releases. The server's plan checks that its release is still there.

## Why the data disk lives here

The Airflow host runs as an Auto Scaling group of one on a Spot instance, so the instance can be replaced at any time. The Postgres data sits on its own volume in the host's Availability Zone. At boot, the host finds the volume by Name tag and attaches it. The volume has `prevent_destroy`, and `final_snapshot = true` keeps a snapshot if I ever destroy it from my laptop.

## Secrets

The secret values are not in Terraform (state would hold them in plain text). I set them by hand as SSM SecureStrings: `aws ssm put-parameter --overwrite --type SecureString`. Which role reads which parameter is in `infra/modules/iam`.

## Cost (Frankfurt list prices)

| Item | Price | Monthly |
|---|---|---|
| EBS gp3 | 0.0952 USD per GB-month, 10 GiB | 0.95 USD |
| S3 Standard | 0.0245 USD per GB-month | cents |
| ECR storage | 0.10 USD per GB-month | about 0.10 to 0.20 USD |

All of it is always on, runtime on or off: about 1.10 USD a month.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `s3_gateway_endpoint_id` | From `network` | The only way the server may reach the buckets |
| `volume_zone` | From `network` | Where the data disk is made. The server has to be in the same zone |

| Output | Read by |
|---|---|
| `landing_bucket_arn`, `ops_bucket_arn`, `ecr_repository_arn` | `iam`, to name exactly these in its policies |
| `landing_bucket` | `host` and `infra/snowflake` |
| `ops_bucket`, `ecr_repository_url`, `volume_name` | `host` |

## What CI may change

The apply role's `stack-storage` policy can create and change everything here but delete none of it: no bucket, repository or volume deletion. The bucket policies refuse those actions on their own as well.

## Proving it

CI plans `infra/aws` on every pull request and every Monday. A plan with no changes means AWS still matches this code.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/modules/network](../network/README.md) | The S3 endpoint for bucket policies |
| Read by | [infra/modules/iam](../iam/README.md) | Bucket and registry ARNs for role policies |
| Read by | [infra/snowflake](../../snowflake/README.md), [infra/modules/host](../host/README.md) | Landing bucket, ECR, volume |
| Written by | [pipeline/extract/](../../../pipeline/extract/README.md), the server's backups | Landing files, `pg_dump` files |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `AccessDenied` on a bucket from the server | Not through the S3 endpoint, or wrong prefix | The `AccessDenied` message names the bucket and action | Check routes and the role's prefixes |
| Can't delete a landing file | On purpose | Bucket policy | Only my admin role can, and versioning keeps it 90 days anyway |
| Volume won't attach | The server isn't in `eu-central-1a`, or lacks `Component=airflow` | `bash scripts/airflow-host.sh status` | Keep the server in subnet a with the tag |
