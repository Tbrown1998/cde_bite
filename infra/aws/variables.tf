variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "image_tag" {
  description = "ECR tag (12-char commit SHA) the host runs. Empty keeps the host off."
  type        = string
}

variable "snowflake_iam_user_arn" {
  description = "The AWS IAM user behind my Snowflake storage integration (terraform -chdir=infra/snowflake output -raw storage_aws_iam_user_arn)."
  type        = string
  default     = ""
}
