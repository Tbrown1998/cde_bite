variable "s3_gateway_endpoint_id" {
  description = "The host role can only reach the buckets through this VPC endpoint."
  type        = string
}

variable "volume_zone" {
  description = "Availability Zone of the host, where its data volume has to be."
  type        = string
}
