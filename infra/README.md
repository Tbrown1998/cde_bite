# infra

Terraform for everything outside the code. Each folder is its own Terraform root ("stack") with its own state file, all in one S3 bucket.

| Folder | What it manages | State key | Runs from |
|---|---|---|---|
| `bootstrap/` | State bucket (versioned, KMS encrypted, public access blocked, TLS only) and its KMS key | `bootstrap/terraform.tfstate` | Laptop, once |
| `google/` | Google Cloud project, Sheets and Drive APIs, Airbyte's service account (no key) | `google/terraform.tfstate` | Laptop (gcloud) |
| `github/` | Repo settings, `protect-main` ruleset, default branch, Actions variable | `github/terraform.tfstate` | Laptop (`gh auth token`) |

Later steps add `network/`, `storage/`, `snowflake/`, `airbyte/` and the hosts.

## Using a stack

```bash
aws sso login                                  # state lives in S3, so every stack needs AWS
cd infra/<folder>
terraform init -backend-config=../backend.hcl  # shared bucket, region and locking
terraform plan
terraform apply
```

`backend.hcl` holds the settings every stack shares; each stack's `versions.tf` adds only its own `key`.

## How state is protected

- Locking: `use_lockfile = true` writes `<key>.tflock` next to the state while a run is active, so two runs can't write at once (S3 native locking, Terraform 1.11+, no DynamoDB).
- Recovery: bucket versioning keeps every earlier state; old versions expire after 90 days, keeping the latest 10.
- Encryption: the bucket's default encryption is our KMS key `alias/cdebite-tfstate`; the bucket policy refuses plain HTTP and uploads that ask for another key.
- Deletion: `prevent_destroy` on the bucket and on the GitHub repo.

Not in Terraform on purpose: the `DOCKERHUB_TOKEN` Actions secret and the SSM secrets (their values would be stored in state), and the "who can create pull requests" setting (not supported by the GitHub provider yet).
