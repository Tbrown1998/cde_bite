# ACCOUNTADMIN-only setup (TERRAFORM role, its users, the credit monitor) is in bootstrap/.

data "terraform_remote_state" "aws" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "aws/terraform.tfstate"
    region = var.region
  }
}

locals {
  network = data.terraform_remote_state.aws.outputs.network
  storage = data.terraform_remote_state.aws.outputs.storage
  iam     = data.terraform_remote_state.aws.outputs.iam

  # Marks objects this repo owns apart from anything made in Snowsight.
  managed = "Managed by Terraform in cde_bite (infra/snowflake)."
}
