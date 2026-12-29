# Everything here outlives the runtime switch.

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id

  # The only ones that may delete old versions or disable the key: my admin role and root.
  admin_principals = [
    "arn:aws:iam::${local.account_id}:role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_AdministratorAccess_*",
    "arn:aws:iam::${local.account_id}:root",
  ]

  host_role_arn = "arn:aws:iam::${local.account_id}:role/cdebite/cdebite-airflow-host"
}

# Random suffix keeps bucket names unique without exposing the account ID.
resource "random_id" "suffix" {
  byte_length = 4
}
