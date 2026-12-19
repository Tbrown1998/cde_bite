variable "name" {
  description = "Bucket name (globally unique)."
  type        = string
}

variable "kms_key_arn" {
  description = "Customer managed key for default encryption. Uploads that ask for any other key are refused."
  type        = string
}

variable "vpc_endpoint_id" {
  description = "S3 gateway endpoint of my VPC. The host role can only reach the bucket through it."
  type        = string
}

variable "host_role_arns" {
  description = "Roles that may only use the bucket from inside my VPC."
  type        = list(string)
}

variable "admin_principals" {
  description = "Principals allowed to delete object versions or change versioning (and, if append_only, to delete objects)."
  type        = list(string)
}

variable "append_only" {
  description = "Refuse s3:DeleteObject to everyone except admin_principals."
  type        = bool
  default     = false
}

variable "expiration_days" {
  description = "Days before current objects expire. null keeps them forever."
  type        = number
  default     = null
}

variable "noncurrent_days" {
  description = "Days an overwritten or deleted object is kept as an older version."
  type        = number
}
