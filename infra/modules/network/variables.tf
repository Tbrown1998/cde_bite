variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "vpc_cidr" {
  description = "Address range of my VPC. 10.20.0.0/16 avoids Docker's 172.17-172.31 defaults and common home router ranges."
  type        = string
  default     = "10.20.0.0/16"
}

variable "private_subnets" {
  description = "One private subnet per Availability Zone. The Airflow host runs in the first one; the second exists so a load balancer or database that needs two AZs can be added later without re-addressing."
  type        = map(string)
  default = {
    "eu-central-1a" = "10.20.0.0/20"
    "eu-central-1b" = "10.20.16.0/20"
  }
}

variable "nat_availability_zone" {
  description = "The one AZ where the NAT gateway is active (manual mode). Must match the AZ of the Airflow host and its EBS volume."
  type        = string
  default     = "eu-central-1a"
}

variable "ssm_interface_endpoints" {
  description = "Private SSM endpoints so Session Manager traffic never leaves the VPC. Off by default: about 0.036 USD per hour while the runtime is on, and the NAT gateway already gives the SSM agent a way out."
  type        = bool
  default     = false
}

variable "flow_log_retention_days" {
  description = "Days to keep VPC flow log files in S3."
  type        = number
  default     = 30
}

variable "runtime_enabled" {
  description = "The runtime switch from infra/runtime.json. Off removes the NAT gateway."
  type        = bool
}
