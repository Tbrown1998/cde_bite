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
  description = "Docker Hub account the CD workflow pushes to (Step 15). Not a secret."
  type        = string
  default     = "tbrown98"
}
