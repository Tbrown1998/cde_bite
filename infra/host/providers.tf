provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = "cdebite"
      Environment = "prod"
      Owner       = "Tbrown1998"
      ManagedBy   = "terraform"
      Component   = "airflow"
      Repo        = "cde_bite"
    }
  }
}
