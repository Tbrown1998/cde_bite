# Added after the first apply: this folder's own state now lives in the bucket it created.
terraform {
  backend "s3" {
    key = "bootstrap/terraform.tfstate"
  }
}
