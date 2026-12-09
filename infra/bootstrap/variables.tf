variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "noncurrent_version_days" {
  description = "How long old state versions are kept before S3 deletes them."
  type        = number
  default     = 90
}
