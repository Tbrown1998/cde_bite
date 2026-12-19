terraform {
  required_version = ">= 1.11"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.13"
    }
  }

  # Bucket, region and locking come from ../backend.hcl:
  # terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "github/terraform.tfstate"
  }
}

# No token in code or in a variable. With no token set, the provider asks the
# GitHub CLI (`gh auth token`) for the one I logged in with, so it only works
# from a laptop where `gh auth status` is green.
provider "github" {
  owner = var.github_owner
}
