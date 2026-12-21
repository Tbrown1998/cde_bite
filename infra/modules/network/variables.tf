variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "vpc_cidr" {
  description = "VPC range. Avoids Docker's 172.17-172.31 defaults and home router ranges."
  type        = string
  default     = "10.20.0.0/16"
}

variable "private_subnets" {
  description = "One private subnet per AZ. The host uses the first; the second is for anything that needs two AZs later."
  type        = map(string)
  default = {
    "eu-central-1a" = "10.20.0.0/20"
    "eu-central-1b" = "10.20.16.0/20"
  }
}

variable "nat_availability_zone" {
  description = "AZ of the NAT gateway, the host and its EBS volume."
  type        = string
  default     = "eu-central-1a"
}

variable "ssm_interface_endpoints" {
  description = "Private SSM endpoints. Off by default (~0.036 USD/hour); NAT already covers the SSM agent."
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
