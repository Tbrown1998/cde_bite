output "host_subnet_id" {
  description = "Subnet the Airflow host launches in (same AZ as the NAT gateway and its EBS volume)."
  value       = aws_subnet.private[local.zone].id
}

output "host_availability_zone" {
  value = local.zone
}

output "airflow_host_security_group_id" {
  value = aws_security_group.airflow_host.id
}

output "s3_gateway_endpoint_id" {
  description = "For bucket policies that only accept traffic from my VPC (aws:SourceVpce)."
  value       = aws_vpc_endpoint.s3.id
}

output "nat_egress_ip" {
  description = "The one public address my traffic leaves from. Snowflake's network policy allows it."
  value       = aws_eip.nat.public_ip
}
