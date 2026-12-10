# My Snowflake account as code: the warehouse, the medallion databases, the access
# roles, the Airflow service user and the storage integration over my landing bucket.
#
# Account-level plumbing that only ACCOUNTADMIN may touch (the TERRAFORM role, the
# users Terraform signs in as, the credit monitor) lives in bootstrap/bootstrap.sql.

data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "network/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "storage" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "storage/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "iam" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "iam/terraform.tfstate"
    region = var.region
  }
}

locals {
  network = data.terraform_remote_state.network.outputs
  storage = data.terraform_remote_state.storage.outputs
  iam     = data.terraform_remote_state.iam.outputs

  # Every object comment ends with this, so anything clicked together in Snowsight
  # stands out from what this repo owns.
  managed = "Managed by Terraform in cde_bite (infra/snowflake)."
}
