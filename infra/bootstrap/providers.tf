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
