provider "aws" {
  region = var.region

  # Tag standard for every AWS resource in the project (Step 2 record).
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
