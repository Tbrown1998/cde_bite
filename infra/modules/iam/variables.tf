variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
}

variable "data_key_arn" {
  description = "My KMS key, which encrypts the buckets, the volume and the SSM secrets."
  type        = string
}

variable "landing_bucket_arn" {
  description = "The host adds files here, and Snowflake reads them."
  type        = string
}

variable "ops_bucket_arn" {
  description = "The host keeps its database backups here."
  type        = string
}

variable "ecr_repository_arn" {
  description = "The host pulls its image from here."
  type        = string
}

variable "snowflake_iam_user_arn" {
  description = "Snowflake's IAM user for the storage integration. Empty until it exists (then only my account is trusted)."
  type        = string
}
