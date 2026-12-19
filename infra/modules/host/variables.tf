variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "name" {
  description = "Name of the launch template, the Auto Scaling group and the instance."
  type        = string
  default     = "cdebite-airflow-host"
}

variable "image_tag" {
  description = "The release: the ECR tag (first 12 characters of the Git commit) of the image the host runs. Empty means no release yet, and the host stays off."
  type        = string

  validation {
    condition     = can(regex("^([0-9a-f]{12})?$", var.image_tag))
    error_message = "Use the first 12 characters of a commit on main whose image CD published, or \"\"."
  }
}

variable "instance_types" {
  description = "Graviton (arm64) types with 2 vCPUs and 8 GiB. Spot picks among them, so one pool running dry doesn't block a start."
  type        = list(string)
  default     = ["m7g.large", "m6g.large", "m8g.large"]

  validation {
    condition     = length(var.instance_types) > 0 && alltrue([for t in var.instance_types : can(regex("^[a-z0-9]+g[a-z]*\\.", t))])
    error_message = "Only Graviton (arm64) types: the AMI is the arm64 one."
  }
}

variable "ami_parameter" {
  description = "Public SSM parameter with the newest Amazon Linux 2023 arm64 AMI. EC2 resolves it at every launch."
  type        = string
  default     = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

variable "root_volume_gb" {
  description = "The instance's own disk: OS, Docker images (about 3 GB for mine) and swap. Gone with the instance."
  type        = number
  default     = 30
}

variable "swap_gb" {
  description = "Swap file on the root disk, so a memory spike slows a task down instead of killing it."
  type        = number
  default     = 4
}

variable "compose_version" {
  description = "Docker Compose release the host installs (Amazon Linux's Docker comes without the plugin)."
  type        = string
  default     = "v5.8.1"
}

variable "compose_sha256" {
  description = "SHA-256 of docker-compose-linux-aarch64 for compose_version, from the release's checksums.txt. The host refuses any other file."
  type        = string
  default     = "e169103deb35aa6633a78eca0a2a0658275d573dd689a33c839c71badfa00cce"

  validation {
    condition     = can(regex("^[0-9a-f]{64}$", var.compose_sha256))
    error_message = "A SHA-256 is 64 hex characters."
  }
}

variable "ssm_prefix" {
  description = "Where my secrets live in SSM Parameter Store (the host role can read only its own, see infra/modules/iam)."
  type        = string
  default     = "/cdebite/shared"
}

variable "snowflake_account" {
  description = "Snowflake account identifier (<organization>-<account>). Not a secret."
  type        = string
  default     = "ZKFALNQ-WD90724"
}

variable "slack_alerts" {
  description = "on posts task failures and run summaries to Slack; off only logs them."
  type        = string
  default     = "on"

  validation {
    condition     = contains(["on", "off"], var.slack_alerts)
    error_message = "on or off."
  }
}

variable "runtime_enabled" {
  description = "The runtime switch from infra/runtime.json. Off keeps the group at zero instances."
  type        = bool
}

variable "network" {
  description = "Outputs of the network module."
  type        = any
}

variable "storage" {
  description = "Outputs of the storage module."
  type        = any
}

variable "iam" {
  description = "Outputs of the iam module."
  type        = any
}

variable "snowflake_user" {
  description = "Snowflake user the Airflow host signs in as (infra/snowflake/users.tf)."
  type        = string
  default     = "AIRFLOW_HOST"
}

variable "snowflake_warehouse" {
  description = "Snowflake warehouse the pipeline runs on (infra/snowflake/warehouse.tf)."
  type        = string
  default     = "CDEBITE_WH"
}
