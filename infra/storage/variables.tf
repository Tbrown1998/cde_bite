variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "state_bucket" {
  description = "Terraform state bucket (same value as ../backend.hcl). Used to read the network stack's outputs."
  type        = string
  default     = "cdebite-tfstate-3ff860b3"
}

variable "host_role_names" {
  description = "IAM role of my EC2 host (created by infra/iam). The buckets refuse it unless the request comes through my VPC's S3 endpoint."
  type        = list(string)
  default     = ["cdebite-airflow-host"]
}

variable "workload_role_path" {
  description = "IAM path of every workload role. Must match infra/iam."
  type        = string
  default     = "/cdebite/"
}

variable "admin_role_pattern" {
  description = "My IAM Identity Center admin role. Only this role (and the root user) may delete object versions, turn off versioning or disable the data key."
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
  description = "Data volumes that outlive the host. The host re-attaches its volume at boot (found by its Name tag), so a rebuilt or replaced instance keeps its data."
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
