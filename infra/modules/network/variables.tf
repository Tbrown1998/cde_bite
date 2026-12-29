variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
}

variable "runtime_enabled" {
  description = "The runtime switch from infra/runtime.json. Off removes the NAT gateway."
  type        = bool
}
