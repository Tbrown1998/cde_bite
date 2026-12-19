# infra/modules/storage

**In one sentence:** Everything that holds data and outlives the runtime switch: my data key, the landing and ops buckets, the image registry and the server's data disk.

<p align="center"><img src="../../../docs/diagrams/png/storage_and_keys.png" alt="Buckets, disk, registry, secrets and the one key" width="100%"></p>

<sub>Still picture: [PNG](../../../docs/diagrams/png/storage_and_keys.png) · Source: [storage_and_keys.mmd](../../../docs/diagrams/src/storage_and_keys.mmd) · [How to read my diagrams](../../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Solid arrows: the KMS key encrypts each store.
- Dashed arrows: what each role may touch, and how.

Switching the runtime off leaves all of it in place.

## What's here

| Resource | Name | Settings |
|---|---|---|
| KMS key | `alias/cdebite-data` | Symmetric, customer managed, yearly rotation, 30-day deletion window. Key policy: IAM decides who uses it, and only my admin role (or root) can disable it, turn off rotation or schedule its deletion |
| Landing bucket | `cdebite-landing-<suffix>` | Raw source files exactly as my dlt pipelines wrote them. Current files never expire; overwritten or deleted versions stay 90 days |
| Ops bucket | `cdebite-ops-<suffix>` | Postgres dumps of the Airflow database and logs under `airflow/`. Everything expires after 30 days |
| ECR repository | `cdebite-airflow` | Immutable tags (the Git SHA), basic scan on push, untagged images removed after 1 day, 20 newest kept |
| EBS volume | `cdebite-airflow-postgres` | gp3, 10 GiB, my key, Component=airflow |

Both buckets come from `modules/private_bucket`, so they share every guard:

- Default encryption with my key and S3 Bucket Keys (one data key per bucket, far fewer KMS calls).
- Versioning on, ACLs off (`BucketOwnerEnforced`), public access blocked.
- Bucket policy: TLS only; uploads that ask for another encryption type or key are refused; the host roles are refused unless the request comes through my VPC's S3 gateway endpoint; only my admin role can delete object versions or change versioning.
- Landing adds one more statement: nobody but my admin role can delete a file. The Airflow host has no delete permission in its own role either, so it takes two mistakes to lose a landing file, and versioning would still keep it.

## Why one key for everything

- One customer managed key costs 1 USD a month; one per purpose would triple that for little gain at this size.
- Each role is still limited to its own data. The roles in `infra/modules/iam` can use the key only through one service (`kms:ViaService`) and only for named buckets or parameters (`kms:EncryptionContext`). S3 puts the bucket's ARN in the context, and SSM puts the parameter's ARN.
- With the AWS managed keys (`aws/s3`, `aws/ssm`, `aws/ebs`) anyone in the account who can call the service can decrypt. A customer managed key adds a second permission check that I control.

## Why the volumes live here

The Airflow host runs as an Auto Scaling group of one on a Spot instance, so the instance can be replaced at any time. The Postgres data sits on its own volume in the host's Availability Zone. At boot, the host finds the volume by Name tag and attaches it. The volume has `prevent_destroy`, and `final_snapshot = true` keeps a snapshot if I ever destroy it from my laptop.

## Secrets

The secret values are not in Terraform (state would hold them in plain text). I set them by hand as SSM SecureStrings and keep them on this key with `scripts/encrypt-secrets-with-data-key.sh`. Which role reads which parameter is in `infra/modules/iam`.

## Cost (Frankfurt list prices)

| Item | Price | Monthly |
|---|---|---|
| KMS key | 1 USD per key per month (the first two yearly rotations add 1 USD each) | 1.00 USD |
| KMS requests | 0.03 USD per 10,000, first 20,000 a month free | about 0 |
| EBS gp3 | 0.0952 USD per GB-month, 10 GiB | 0.95 USD |
| S3 Standard | 0.0245 USD per GB-month | cents |
| ECR storage | 0.10 USD per GB-month | about 0.10 to 0.20 USD |

All of it is always on, runtime on or off: about 2.10 USD a month.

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
