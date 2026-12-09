variable "github_owner" {
  description = "GitHub account that owns the repo."
  type        = string
  default     = "Tbrown1998"
}

variable "repository_name" {
  description = "The project repo."
  type        = string
  default     = "cde_bite"
}

variable "dockerhub_username" {
  description = "Docker Hub account the CD workflow pushes the image to. Not a secret."
  type        = string
  default     = "tbrown98"
}

variable "state_bucket" {
  description = "Terraform state bucket (same value as ../backend.hcl), used to read infra/ci's outputs."
  type        = string
  default     = "cdebite-tfstate-3ff860b3"
}
