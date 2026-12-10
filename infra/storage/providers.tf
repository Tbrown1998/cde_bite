provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "cdebite"
      Environment = "shared"
      Owner       = "Tbrown1998"
      ManagedBy   = "terraform"
      Component   = "storage"
      Repo        = "cde_bite"
    }
  }
}
