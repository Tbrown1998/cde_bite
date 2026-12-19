terraform {
  required_version = ">= 1.11"

  required_providers {
    snowflake = {
      source  = "snowflakedb/snowflake"
      version = "~> 2.24.0"
    }
  }

  # Bucket, region and locking come from ../backend.hcl:
  # terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "snowflake/terraform.tfstate"
  }
}

# Terraform signs in to Snowflake with workload identity federation: the driver signs
# an AWS STS request with whatever AWS session is active, and Snowflake maps that IAM
# role to one of its users. No password, key pair or token is stored anywhere.
#
#   Who runs it                 AWS role                         Snowflake user (SNOWFLAKE_USER)
#   CI plan (PRs, main, drift)  cdebite-github-plan              CI_TERRAFORM_PLAN
#   CI apply (after approval)   cdebite-github-apply             CI_TERRAFORM_APPLY
#   Me, on my laptop            my IAM Identity Center admin     LAPTOP_ADMIN
#
# Those three users and the TERRAFORM role are created once by bootstrap/bootstrap.sql,
# outside this stack, so Terraform can never change its own access.

provider "snowflake" {
  organization_name          = var.snowflake_organization_name
  account_name               = var.snowflake_account_name
  role                       = "TERRAFORM"
  authenticator              = "WORKLOAD_IDENTITY"
  workload_identity_provider = "AWS"
  # user comes from the SNOWFLAKE_USER environment variable (see the table above).
}
