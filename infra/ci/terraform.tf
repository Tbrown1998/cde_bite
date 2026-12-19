terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Bucket, region and locking come from ../backend.hcl:
  # terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "ci/terraform.tfstate"
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "cdebite"
      Environment = "shared"
      Owner       = "Tbrown1998"
      ManagedBy   = "terraform"
      Component   = "ci"
      Repo        = "cde_bite"
    }
  }
}
