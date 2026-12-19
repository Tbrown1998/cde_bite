terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source = "hashicorp/aws"
      # Regional NAT gateways (availability_mode) arrived in 6.24.
      version = ">= 6.24, < 7.0"
    }
  }
}
