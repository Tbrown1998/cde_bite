# The host, storage and Snowflake stacks read these through terraform_remote_state.

output "vpc_id" {
  value = aws_vpc.main.id
}

output "vpc_cidr" {
  value = aws_vpc.main.cidr_block
}

output "private_subnet_ids" {
  description = "Private subnet ID per Availability Zone."
  value       = { for az, s in aws_subnet.private : az => s.id }
}

output "host_subnet_id" {
  description = "Subnet the hosts launch in (same AZ as the NAT gateway and the EBS volumes)."
  value       = aws_subnet.private[local.host_subnet_az].id
}

output "host_availability_zone" {
  value = local.host_subnet_az
}

output "airflow_host_security_group_id" {
  value = aws_security_group.airflow_host.id
}

output "airbyte_host_security_group_id" {
  value = aws_security_group.airbyte_host.id
}

output "s3_gateway_endpoint_id" {
  description = "For bucket policies that only accept traffic from my VPC (aws:SourceVpce)."
  value       = aws_vpc_endpoint.s3.id
}

output "nat_egress_ip" {
  description = "The one public address my traffic leaves from. Snowflake's network policy allows it."
  value       = aws_eip.nat.public_ip
}

output "nat_gateway_id" {
  description = "Empty while the runtime is off."
  value       = one(aws_nat_gateway.regional[*].id)
}

output "runtime_enabled" {
  value = local.runtime_enabled
}

output "flow_logs_bucket" {
  value = aws_s3_bucket.flow_logs.id
}
