variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "state_bucket" {
  description = "Terraform state bucket (same value as ../backend.hcl). Used to read the storage stack's outputs."
  type        = string
  default     = "cdebite-tfstate-3ff860b3"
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
  description = "SSM parameters the Airflow host reads: the Slack webhook for alerts, and the source credentials and sheet IDs my dlt pipelines use."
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
  description = "The AWS IAM user Snowflake uses for my storage integration (DESC INTEGRATION shows it as STORAGE_AWS_IAM_USER_ARN, and infra/snowflake outputs it). Empty until the integration exists; until then only my own account can assume the role."
  type        = string
  default     = ""

  validation {
    condition     = var.snowflake_iam_user_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:user/[A-Za-z0-9+=,.@_/-]+$", var.snowflake_iam_user_arn))
    error_message = "Use the IAM user ARN from: terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn"
  }
}
