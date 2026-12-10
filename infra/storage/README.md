# infra/storage

Everything that holds data and must outlive the runtime switch: my data key, the landing and ops buckets, the image registry and the Airflow host's data volume. Switching the runtime off leaves all of it in place.

```mermaid
flowchart LR
  key["KMS key<br/>alias/cdebite-data"]
  subgraph s3["S3 (through my VPC's gateway endpoint)"]
    landing[("cdebite-landing-*<br/>append-only, versioned")]
    ops[("cdebite-ops-*<br/>backups and logs, 30 days")]
  end
  ecr[("ECR cdebite-airflow<br/>immutable tags")]
  subgraph az["eu-central-1a"]
    pg[("EBS cdebite-airflow-postgres<br/>gp3 10 GiB")]
  end
  ssm["SSM secrets<br/>/cdebite/shared/*"]

  key --> landing & ops & pg & ssm
```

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
- Each role is still limited to its own data. The roles in `infra/iam` can use the key only through one service (`kms:ViaService`) and only for named buckets or parameters (`kms:EncryptionContext`). S3 puts the bucket's ARN in the context, and SSM puts the parameter's ARN.
- With the AWS managed keys (`aws/s3`, `aws/ssm`, `aws/ebs`) anyone in the account who can call the service can decrypt. A customer managed key adds a second permission check that I control.

## Why the volumes live here

The Airflow host runs as an Auto Scaling group of one on a Spot instance, so the instance can be replaced at any time. The Postgres data sits on its own volume in the host's Availability Zone. At boot, the host finds the volume by Name tag and attaches it. The volume has `prevent_destroy`, and `final_snapshot = true` keeps a snapshot if I ever destroy it from my laptop.

## Secrets

The secret values are not in Terraform (state would hold them in plain text). I set them by hand as SSM SecureStrings and keep them on this key with `scripts/encrypt-secrets-with-data-key.sh`. Which role reads which parameter is in `infra/iam`.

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

```bash
bash scripts/check-storage-and-roles.sh
```
