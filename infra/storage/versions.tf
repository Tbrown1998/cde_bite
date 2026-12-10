terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.24, < 7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Bucket, region and locking come from ../backend.hcl:
  # terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "storage/terraform.tfstate"
  }
}
