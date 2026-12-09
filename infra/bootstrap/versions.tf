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

  # The first apply runs with local state, because the bucket doesn't exist yet.
  # After that, backend.tf moves this folder's own state into the bucket it created.
}
