terraform {
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # State lives in the shared S3 bucket (Step 4). Bucket, region and locking come from
  # ../backend.hcl: terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "google/terraform.tfstate"
  }
}
