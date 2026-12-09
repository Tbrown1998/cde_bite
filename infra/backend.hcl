# Shared S3 backend settings for every Terraform folder under infra/.
# Each folder adds only its own key. Use with: terraform init -backend-config=../backend.hcl
bucket       = "cdebite-tfstate-3ff860b3"
region       = "eu-central-1"
use_lockfile = true # S3 native lock file next to the state, no DynamoDB table (D10)
# No encrypt line on purpose: with no key named it asks S3 for AES256 and skips our KMS key.
# Without it, the bucket default (our KMS key) encrypts every state and lock file.
