terraform {
  required_version = ">= 1.11"

  required_providers {
    github = {
      source  = "integrations/github"
      version = "~> 6.13"
    }
  }
}

# No token: the provider falls back to `gh auth token`, so this only runs from my laptop.
provider "github" {
  owner = var.github_owner
}
