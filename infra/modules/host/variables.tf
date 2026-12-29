variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
}

variable "runtime_enabled" {
  description = "The runtime switch from infra/runtime.json. Off keeps the group at zero instances."
  type        = bool
}

variable "image_tag" {
  description = "ECR tag (12-char commit SHA) the host runs. Empty keeps the host off."
  type        = string

  validation {
    condition     = can(regex("^([0-9a-f]{12})?$", var.image_tag))
    error_message = "Use the first 12 characters of a commit on main whose image CD published, or \"\"."
  }
}

variable "ecr_repository_url" {
  description = "Where the host pulls the image from."
  type        = string
}

variable "subnet_id" {
  description = "The private subnet in the data volume's Availability Zone."
  type        = string
}

variable "security_group_id" {
  description = "No inbound, outbound HTTPS and Postgres only."
  type        = string
}

variable "instance_profile" {
  description = "Gives the host its IAM role."
  type        = string
}

variable "volume_name" {
  description = "Name tag of the data volume the host attaches at boot."
  type        = string
}

variable "landing_bucket" {
  description = "Where the extracts write."
  type        = string
}

variable "ops_bucket" {
  description = "Where the host keeps its database backups."
  type        = string
}
