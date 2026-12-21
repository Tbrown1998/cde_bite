# Regional NAT gateway in manual mode: no public subnet needed, and I pick the AZ and EIP
# (automatic mode would add IPs and break the Snowflake allowlist).

# Fixed egress IP, outside the runtime switch so it never changes.
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "cdebite-nat-egress"
  }

  lifecycle {
    prevent_destroy = true
  }
}

# ~0.052 USD/hour, so it only exists while the runtime is on.
resource "aws_nat_gateway" "regional" {
  count = local.runtime_enabled ? 1 : 0

  vpc_id            = aws_vpc.main.id
  availability_mode = "regional"

  availability_zone_address {
    availability_zone = var.nat_availability_zone
    allocation_ids    = [aws_eip.nat.allocation_id]
  }

  tags = {
    Name = "cdebite-nat"
  }

  depends_on = [aws_internet_gateway.main]
}

resource "aws_route" "private_default" {
  count = local.runtime_enabled ? 1 : 0

  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.regional[0].id
}

resource "aws_flow_log" "nat" {
  count = local.runtime_enabled ? 1 : 0

  regional_nat_gateway_id  = aws_nat_gateway.regional[0].id
  traffic_type             = "ALL"
  log_destination_type     = "s3"
  log_destination          = "${aws_s3_bucket.flow_logs.arn}/nat/"
  max_aggregation_interval = 60

  destination_options {
    file_format                = "parquet"
    hive_compatible_partitions = true
    per_hour_partition         = true
  }

  tags = {
    Name = "cdebite-nat-flow-log"
  }

  depends_on = [aws_s3_bucket_policy.flow_logs]
}
