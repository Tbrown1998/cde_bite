variable "host_role_names" {
  description = "The host role. Buckets refuse it outside my VPC's S3 endpoint."
  type        = list(string)
  default     = ["cdebite-airflow-host"]
}

variable "workload_role_path" {
  description = "IAM path of every workload role. Must match infra/modules/iam."
  type        = string
  default     = "/cdebite/"
}

variable "admin_role_pattern" {
  description = "My admin role: the only one (besides root) that may delete versions or disable the key."
  type        = string
  default     = "role/aws-reserved/sso.amazonaws.com/*AWSReservedSSO_AdministratorAccess_*"
}

variable "landing_noncurrent_days" {
  description = "Days an overwritten or deleted landing file is kept as an older version before S3 removes it."
  type        = number
  default     = 90
}

variable "ops_retention_days" {
  description = "Days to keep backups and logs in the ops bucket."
  type        = number
  default     = 30
}

variable "volumes" {
  description = "Data volumes that outlive the host, re-attached at boot by Name tag."
  type = map(object({
    name    = string
    size_gb = number
    purpose = string
  }))
  default = {
    airflow = {
      name    = "cdebite-airflow-postgres"
      size_gb = 10
      purpose = "Airflow metadata database (Postgres data directory)"
    }
  }
}

variable "ecr_repository_name" {
  description = "ECR repository for my Airflow image. Must match infra/ci (the image role pushes here)."
  type        = string
  default     = "cdebite-airflow"
}

variable "network" {
  description = "Outputs of the network module: the S3 gateway endpoint and the host's Availability Zone."
  type        = any
}
