variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "workload_role_path" {
  description = "IAM path of every role here. CI may only create roles under this path (infra/ci)."
  type        = string
  default     = "/cdebite/"
}

variable "workload_boundary_name" {
  description = "Permissions boundary from infra/ci. CI can only create roles that carry it."
  type        = string
  default     = "cdebite-workload-boundary"
}

variable "ssm_prefix" {
  description = "Where my secrets live in SSM Parameter Store."
  type        = string
  default     = "/cdebite/shared"
}

# The secrets the Airflow host may read, relative to ssm_prefix. It can read and
# decrypt exactly these and nothing else. The values are set by hand (never in
# Terraform, so they never reach state) and encrypted with my data key.
variable "airflow_secrets" {
  description = "SSM parameters the host may read."
  type        = list(string)
  default = [
    "slack/alerts_webhook_url",
    "supabase/credentials",
    "google/sheets_sa_key",
    "google/sheet_ids",
    "bootcamp/aws_access_key_id",
    "bootcamp/aws_secret_access_key",
  ]
}

variable "snowflake_iam_user_arn" {
  description = "Snowflake's IAM user for the storage integration. Empty until it exists (then only my account is trusted)."
  type        = string
  default     = ""

  validation {
    condition     = var.snowflake_iam_user_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:user/[A-Za-z0-9+=,.@_/-]+$", var.snowflake_iam_user_arn))
    error_message = "Use the IAM user ARN from: terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn"
  }
}

variable "storage" {
  description = "Outputs of the storage module: the data key, buckets, ECR repository and volume."
  type        = any
}
