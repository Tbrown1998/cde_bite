terraform {
  # terraform init -backend-config=../backend.hcl
  backend "s3" {
    key = "github/terraform.tfstate"
  }
}
