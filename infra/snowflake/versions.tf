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
