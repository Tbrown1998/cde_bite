terraform {
  required_version = ">= 1.11" # 1.11+ is needed for S3 native locking (use_lockfile)

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # The first apply runs with this backend block commented out, because the bucket
  # doesn't exist yet. After that, this folder's own state lives in the bucket it created.
  backend "s3" {
    key = "bootstrap/terraform.tfstate"
  }
}

provider "aws" {
  region = var.region

  # My tag standard for every AWS resource in the project.
  default_tags {
    tags = {
      Project     = "cdebite"
      Environment = "shared"
      Owner       = "Tbrown1998"
      ManagedBy   = "terraform"
      Component   = "tfstate"
      Repo        = "cde_bite"
    }
  }
}
