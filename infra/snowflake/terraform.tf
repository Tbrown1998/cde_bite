terraform {
  required_version = ">= 1.11"

  required_providers {
    snowflake = {
      source  = "snowflakedb/snowflake"
      version = "~> 2.24.0"
    }
  }

  # terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "snowflake/terraform.tfstate"
  }
}

# Signs in with workload identity: Snowflake maps the active AWS role to a user.
#   CI plan -> CI_TERRAFORM_PLAN, CI apply -> CI_TERRAFORM_APPLY, my laptop -> LAPTOP_ADMIN
# Those users are created by bootstrap.sql so Terraform can't change its own access.

provider "snowflake" {
  organization_name          = var.snowflake_organization_name
  account_name               = var.snowflake_account_name
  role                       = "TERRAFORM"
  authenticator              = "WORKLOAD_IDENTITY"
  workload_identity_provider = "AWS"
  # user comes from SNOWFLAKE_USER.
}
