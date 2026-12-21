# terraform init -backend-config=../backend.hcl
bucket       = "cdebite-tfstate-3ff860b3"
region       = "eu-central-1"
use_lockfile = true # S3 native lock file next to the state, no DynamoDB table
# No encrypt line: it would force AES256 instead of the bucket's KMS default.
