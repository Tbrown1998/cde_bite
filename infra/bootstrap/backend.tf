terraform {
  # First apply runs with this block commented out: the bucket doesn't exist yet.
  backend "s3" {
    key = "bootstrap/terraform.tfstate"
  }
}
