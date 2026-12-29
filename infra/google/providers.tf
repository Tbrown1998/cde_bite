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
}

provider "google" {
  region = var.region

  default_labels = {
    project     = "cdebite"
    environment = "shared"
    owner       = "tbrown1998"
    managed_by  = "terraform"
    component   = "extract"
    repo        = "cde_bite"
  }
}
