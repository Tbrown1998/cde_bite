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
    key = "aws/terraform.tfstate"
  }
}

# One provider per module, so every resource keeps its own Component tag for cost reports.
# The tags are the same everywhere else.
locals {
  tags = {
    Project     = "cdebite"
    Environment = "shared"
    Owner       = "Tbrown1998"
    ManagedBy   = "terraform"
    Repo        = "cde_bite"
  }
}

provider "aws" {
  alias  = "account"
  region = var.region
  default_tags { tags = merge(local.tags, { Component = "account" }) }
}

provider "aws" {
  alias  = "network"
  region = var.region
  default_tags { tags = merge(local.tags, { Component = "network" }) }
}

provider "aws" {
  alias  = "storage"
  region = var.region
  default_tags { tags = merge(local.tags, { Component = "storage" }) }
}

provider "aws" {
  alias  = "iam"
  region = var.region
  default_tags { tags = merge(local.tags, { Component = "iam" }) }
}

provider "aws" {
  alias  = "host"
  region = var.region
  default_tags { tags = merge(local.tags, { Environment = "prod", Component = "airflow" }) }
}
