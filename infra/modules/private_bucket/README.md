# infra/modules/private_bucket

**In one sentence:** One S3 bucket with every guard I want on all of them, so landing and ops can't end up protected differently.

<p align="center"><img src="../../../docs/diagrams/png/storage_and_keys.png" alt="Buckets, disk, registry, secrets and the one key" width="100%"></p>

How to read it:

- The landing and ops buckets in the picture are both made by this module.
- Solid arrows: my key encrypts each one. Dashed arrows: what each role may do there.

[`storage`](../storage/README.md) calls it twice. It has no picture, state or provider of its own.

## Files

| File | What's in it |
|---|---|
| `main.tf` | The bucket, its six settings and its policy |
| `variables.tf` | Eight inputs |
| `outputs.tf` | The bucket's name and ARN |
| `versions.tf` | Provider versions |

## Everything in state

7 resources per bucket. In state they start with `module.storage.module.landing_bucket.` or `module.storage.module.ops_bucket.`

| Address | What it does | Why |
|---|---|---|
| `aws_s3_bucket.this` | The bucket | `prevent_destroy`, so no plan can delete it |
| `aws_s3_bucket_ownership_controls.this` | Switches off ACLs | One way to give access (policies), not two |
| `aws_s3_bucket_public_access_block.this` | All four blocks on | It can't be made public, even by mistake |
| `aws_s3_bucket_versioning.this` | Keeps old versions | An overwrite or a delete can be undone |
| `aws_s3_bucket_server_side_encryption_configuration.this` | Encrypts with my key by default | Reading a file takes permission on the file and on the key. A bucket key keeps the KMS calls few |
| `aws_s3_bucket_lifecycle_configuration.this` | Deletes what's past its time | Current files only if `expiration_days` is set, old versions always, unfinished uploads after 7 days |
| `aws_s3_bucket_policy.this` | Refuses six things | Below |

## The bucket policy

It only refuses. Access is given in each role's own policy, and a refusal here wins over any permission there.

| Statement | Refuses | What it protects against |
|---|---|---|
| `DenyInsecureTransport` | Any request over plain HTTP | Someone reading files on the way |
| `DenyNonKmsEncryptionHeader` | An upload that asks for another kind of encryption | A file saved outside my key's control |
| `DenyOtherKmsKeys` | An upload that asks for another key | The same, with a key I don't own |
| `HostsOnlyThroughMyVpcEndpoint` | The server's role, unless the request comes through my S3 endpoint | Stolen server credentials: outside my network they open nothing here |
| `OnlyAdminRemovesHistory` | Deleting an old version or pausing versioning, except by my admin role or root | A mistake, or a break-in, that wipes the undo history |
| `AppendOnly` (landing only) | Deleting a file, except by my admin role or root | Losing what a source sent |

An upload that doesn't mention encryption is fine: S3 uses the bucket's default, which is my key.

## A landing file, deleted by mistake

1. A bug in the pipeline tries to delete a file. The server's role has no delete permission, so AWS refuses.
2. Suppose someone adds that permission by mistake. `AppendOnly` still refuses.
3. Suppose I delete it myself with my admin role. Versioning hides the file and keeps it for 90 days, and I can bring it back.

## Inputs and outputs

| Input | Default | Landing | Ops |
|---|---|---|---|
| `name` | None | `cdebite-landing-<suffix>` | `cdebite-ops-<suffix>` |
| `append_only` | `false` | `true` | `false` |
| `expiration_days` | None: files stay forever | None | `30` |
| `noncurrent_days` | None | `90` | `7` |
| `kms_key_arn` | None | My data key | The same |
| `vpc_endpoint_id` | None | My S3 endpoint | The same |
| `host_role_arns` | None | The server's role | The same |
| `admin_principals` | None | My admin role and root | The same |

| Output | Read by |
|---|---|
| `id`, `arn` | [`storage`](../storage/README.md), which passes them on |

A third bucket would be another `module` block in `storage/buckets.tf` with its own name and numbers. If its name doesn't start with `cdebite-landing-` or `cdebite-ops-`, CI's storage policy needs that name too.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Called by | [infra/modules/storage](../storage/README.md) | Names, the key, the endpoint, the retention days |
| Written by | [pipeline/extract/](../../../pipeline/extract/README.md) | Landing files |
| Written by | [infra/modules/host](../host/README.md) | Database backups, to ops |
| Read by | Snowflake, through [the landing role](../iam/README.md) | Landing files |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `AccessDenied` ... `explicit deny in a resource-based policy` | One of the six refusals above | The message names the action. Check who asked, from where, and with which key | Usually the request left through the wrong route, or came from my laptop using the server's role |
| An upload is refused though the role allows it | The tool asks for another kind of encryption or another key | Its encryption setting | Remove the setting and let the bucket's default apply |
| Files I expected in ops are gone | They passed 30 days | The file's date | Expected. Raise `ops_retention_days` to keep them longer |
| `Instance cannot be destroyed` in a plan | The bucket would be deleted or renamed | The plan names the reason | Don't rename a bucket that holds data |
