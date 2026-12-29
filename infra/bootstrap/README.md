# infra/bootstrap

**In one sentence:** The one stack I apply by hand, once, before anything else: the encrypted S3 bucket that holds every other stack's Terraform state, and its KMS key.

<p align="center"><img src="../../docs/diagrams/png/terraform_stacks.png" alt="Every Terraform stack and which one reads which" width="80%"></p>

How to read it:

- Each box is one folder under `infra/`, with its own state file.
- The dotted line from `bootstrap` shows that every other stack keeps its state in the bucket made here.

## Why it exists

Terraform remembers what it built in a "state" file. Every stack keeps that file in one S3 bucket. That bucket has to exist before any stack can start, so this folder makes it, using a state file on my laptop the very first time and then moving its own state into the bucket it just made.

## Files

| File | What's in it |
|---|---|
| `backend.tf` | This root's own state key. Commented out for the very first apply |
| `providers.tf` | Versions, region and tags (`Component=tfstate`) |
| `main.tf` | The key, the bucket, its settings and its policy |
| `variables.tf`, `outputs.tf` | Two inputs, three outputs |

## Everything in state

10 resources. The bucket is one resource and each of its settings is another, which is how the AWS provider models S3.

| Address | Real name | Why it exists |
|---|---|---|
| `random_id.suffix` | 8 characters | Bucket names are shared by everyone on AWS, so mine needs a unique ending. It also keeps my account ID out of the name |
| `aws_kms_key.state` | A key of my own | Encrypts every state file. State can hold sensitive values, and my own key adds a second permission check on top of S3's |
| `aws_kms_alias.state` | `alias/cdebite-tfstate` | A readable name for the key, which `infra/ci` looks it up by |
| `aws_s3_bucket.state` | `cdebite-tfstate-<suffix>` | The bucket itself, with `prevent_destroy` |
| `aws_s3_bucket_ownership_controls.state` | Bucket owner enforced | Switches off ACLs, the old per-file permissions, so only policies count |
| `aws_s3_bucket_public_access_block.state` | All four blocks on | No policy or ACL can ever make it public |
| `aws_s3_bucket_versioning.state` | Enabled | Every save keeps the one before, so a bad state can be rolled back |
| `aws_s3_bucket_server_side_encryption_configuration.state` | KMS, my key | New files are encrypted with my key without being asked. A bucket key keeps KMS calls, and their cost, low |
| `aws_s3_bucket_lifecycle_configuration.state` | `expire-old-state-versions` | Old versions go after 90 days, but the newest 10 always stay. It also clears what's left of deleted lock files and of uploads that never finished |
| `aws_s3_bucket_policy.state` | Three refusals | See below |

The policy refuses plain HTTP, uploads that ask for another kind of encryption, and uploads that ask for another key. It names what's refused, not who's allowed: access comes from each role's own policy.

## How the first apply works

The bucket can't store its own state before it exists, so the first run goes in two steps:

1. With the `backend "s3"` block in `backend.tf` commented out, `terraform apply` builds the bucket and keeps the state in a file on my laptop.
2. The bucket name goes into [`../backend.hcl`](../backend.hcl), the block comes back, and `terraform init -backend-config=../backend.hcl -migrate-state` moves the laptop file into the bucket.

From then on it's a root like any other. [`../backend.hcl`](../backend.hcl) points every root at this bucket with `use_lockfile = true`: while a run is active, a small `.tflock` file sits next to the state and stops a second run from writing.

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `region` | `eu-central-1` | Frankfurt |
| `noncurrent_version_days` | `90` | How long an old state version is kept |

| Output | Used for |
|---|---|
| `state_bucket` | The value in `../backend.hcl` |
| `state_kms_key_arn` | Reference: the key the CI roles need for state |
| `state_kms_alias` | The name `infra/ci` finds the key by |

## Running it

```bash
aws sso login
cd infra/bootstrap
terraform init -backend-config=../backend.hcl
terraform plan        # should say "No changes"
```

CI plans this folder on every pull request but never applies it: a CI role that could change the state bucket could also wipe the record of everything else.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Holds the state of | Every folder under [infra/](../README.md) | `<folder>/terraform.tfstate` |
| Read by | [infra/ci](../ci/README.md) | The key alias, so CI roles may use it for state only |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `Error acquiring the state lock` | Another run is active, or a crashed run left its lock file | The message names the lock's owner and time | Wait; if the run is dead, `terraform force-unlock <id>` |
| `AccessDenied` on the state file | My SSO session expired, or the bucket policy refused plain HTTP or another key | `aws sts get-caller-identity` | `aws sso login`; never set `encrypt` in `backend.hcl` |
| A state file looks wrong after a bad apply | A run wrote bad state | `aws s3api list-object-versions` on the key | Copy the previous version back over the current one |
