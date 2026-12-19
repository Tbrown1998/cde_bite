variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "image_tag" {
  description = "The release the Airflow host runs: the ECR tag (first 12 characters of a Git commit on main). Empty keeps the host off."
  type        = string
}

variable "snowflake_iam_user_arn" {
  description = "The AWS IAM user behind my Snowflake storage integration (terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn)."
  type        = string
  default     = ""
}
