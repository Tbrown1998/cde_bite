# Everything here outlives the runtime switch.

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  network    = var.network

  admin_principals = [
    "arn:aws:iam::${local.account_id}:${var.admin_role_pattern}",
    "arn:aws:iam::${local.account_id}:root",
  ]

  host_role_arns = [for name in var.host_role_names : "arn:aws:iam::${local.account_id}:role${var.workload_role_path}${name}"]
}

# Random suffix keeps bucket names unique without exposing the account ID.
resource "random_id" "suffix" {
  byte_length = 4
}
