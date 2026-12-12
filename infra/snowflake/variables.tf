variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket. Used to read the other stacks' state."
  type        = string
  default     = "eu-central-1"
}

variable "state_bucket" {
  description = "Terraform state bucket (same value as ../backend.hcl). Used to read the network, storage and iam outputs."
  type        = string
  default     = "cdebite-tfstate-3ff860b3"
}

# The account identifier is <organization>-<account>. Neither part is a secret: it's
# in every Snowflake URL, and logins still need a mapped AWS role (or my MFA).
variable "snowflake_organization_name" {
  description = "First half of my Snowflake account identifier."
  type        = string
}

variable "snowflake_account_name" {
  description = "Second half of my Snowflake account identifier."
  type        = string
}

variable "warehouse_size" {
  description = "X-Small is 1 credit per running hour, plenty for this data volume."
  type        = string
  default     = "XSMALL"
}

variable "warehouse_auto_suspend_seconds" {
  description = "Suspend after this many idle seconds. 60 is the shortest that still keeps the warehouse cache between back-to-back queries."
  type        = number
  default     = 60
}

variable "statement_timeout_seconds" {
  description = "Cancel any statement running longer than this, so a runaway query can't burn credits all night."
  type        = number
  default     = 3600
}

variable "ci_dbt_role_name" {
  description = "AWS role pull request dbt builds sign in with. Must match dbt_role_name in infra/ci."
  type        = string
  default     = "cdebite-github-dbt"
}
