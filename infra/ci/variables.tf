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

# GitHub puts these numeric IDs into the OIDC subject for repos created after
# July 2026 ("immutable subjects"). If the repo were deleted and someone recreated
# one with the same name, it would get a new ID, so its tokens wouldn't match.
# Neither ID is secret: both are public on the GitHub API.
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
  description = "Folders under infra/ that the apply role may change. Everything else is applied from my laptop. snowflake needs no AWS permissions beyond its own state: it only reads other stacks' outputs and signs in to Snowflake."
  type        = list(string)
  default     = ["account", "network", "storage", "iam", "snowflake", "host"]
}

variable "host_group_name" {
  description = "The Airflow host's Auto Scaling group (infra/host). The apply role may change only this group."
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
  description = "How long a CI session lasts. One hour is the shortest AWS allows and is plenty for a plan or apply."
  type        = number
  default     = 3600
}

variable "workload_role_path" {
  description = "IAM path for the roles my workloads use (the Airflow host, Snowflake). CI may only create and change roles under this path, and only with the workload boundary attached."
  type        = string
  default     = "/cdebite/"
}
