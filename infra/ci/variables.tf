variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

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

# Part of the immutable OIDC subject: a recreated repo with the same name gets a new ID.
variable "github_owner_id" {
  description = "Numeric ID of my GitHub account (gh api users/Tbrown1998 --jq .id)."
  type        = number

  validation {
    condition     = var.github_owner_id > 0
    error_message = "Set github_owner_id in terraform.tfvars (gh api users/Tbrown1998 --jq .id)."
  }
}

variable "repository_id" {
  description = "Numeric ID of the repo (gh api repos/Tbrown1998/cde_bite --jq .id)."
  type        = number
}

variable "use_immutable_subject" {
  description = "true when the repo's OIDC subject looks like repo:owner@id/repo@id. Check with: gh api repos/Tbrown1998/cde_bite/actions/oidc/customization/sub"
  type        = bool
  default     = true
}

variable "state_bucket" {
  description = "Terraform state bucket from infra/bootstrap (same value as ../backend.hcl)."
  type        = string
  default     = "cdebite-tfstate-3ff860b3"
}

variable "apply_stacks" {
  description = "Roots the apply role may change. The rest are applied from my laptop."
  type        = list(string)
  default     = ["aws", "snowflake"]
}

variable "host_group_name" {
  description = "The Airflow host's Auto Scaling group (infra/modules/host). The apply role may change only this group."
  type        = string
  default     = "cdebite-airflow-host"
}

variable "ecr_repository_name" {
  description = "ECR repository the image role pushes the Airflow image to."
  type        = string
  default     = "cdebite-airflow"
}

variable "dbt_role_name" {
  description = "Role pull request dbt builds sign in to Snowflake with. infra/snowflake maps the CI_DBT user to this name, so the two must match."
  type        = string
  default     = "cdebite-github-dbt"
}

variable "max_session_seconds" {
  description = "CI session length (AWS minimum)."
  type        = number
  default     = 3600
}

variable "workload_role_path" {
  description = "IAM path of workload roles. CI may only manage roles under it, with the workload boundary."
  type        = string
  default     = "/cdebite/"
}
