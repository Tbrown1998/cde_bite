# Storage that must outlive the runtime switch: my data key, the landing and ops
# buckets, the image registry and the Airflow host's data volume. None of it depends on
# infra/runtime.json; switching the runtime off leaves all of it in place.

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  network    = var.network

  # Who may do the few things nobody else can: my admin role and the root user.
  admin_principals = [
    "arn:aws:iam::${local.account_id}:${var.admin_role_pattern}",
    "arn:aws:iam::${local.account_id}:root",
  ]

  host_role_arns = [for name in var.host_role_names : "arn:aws:iam::${local.account_id}:role${var.workload_role_path}${name}"]
}

# Bucket names are global, so a random suffix keeps mine unique without putting
# the account ID into a public repo.
resource "random_id" "suffix" {
  byte_length = 4
}
