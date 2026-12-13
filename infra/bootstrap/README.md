# infra/bootstrap

**In one sentence:** The one stack I apply by hand, once, before anything else: the encrypted S3 bucket that holds every other stack's Terraform state, and its KMS key.

<p align="center"><img src="../../docs/diagrams/png/terraform_stacks.png" alt="Every Terraform stack and which one reads which" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/terraform_stacks.png) · Source: [terraform_stacks.mmd](../../docs/diagrams/src/terraform_stacks.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- Each box is one folder under `infra/`, with its own state file.
- The dotted line from `bootstrap` shows that every other stack keeps its state in the bucket made here.

## Why it exists

Terraform remembers what it built in a "state" file. Every stack keeps that file in one S3 bucket. That bucket has to exist before any stack can start, so this folder makes it, using a state file on my laptop the very first time and then moving its own state into the bucket it just made.

## What's here

| Resource | Name | Settings |
|---|---|---|
| S3 bucket | `cdebite-tfstate-<suffix>` | Versioned, public access blocked, ACLs off, TLS only, uploads must use my key |
| KMS key | `alias/cdebite-tfstate` | Encrypts every state and lock file; yearly rotation |
| Lifecycle rule | on the bucket | Old versions of a state file expire after 90 days, keeping the latest 10 |
| `prevent_destroy` | on the bucket | `terraform destroy` refuses to delete it |

`../backend.hcl` points every stack at this bucket with `use_lockfile = true`, so a lock file next to the state stops two runs writing at once (no DynamoDB table needed).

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
