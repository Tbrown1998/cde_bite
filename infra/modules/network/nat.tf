# Outbound internet for the private subnets: a regional NAT gateway in manual mode.
#
# Regional: it attaches to the VPC, not to a subnet, so I need no public subnet to
#   host it. AWS gives it its own route table with the route to the internet gateway.
# Manual mode: I choose the AZ and the Elastic IP. In automatic mode AWS would
#   expand into every AZ with resources and add IPs on its own, which costs more and
#   changes the address that Snowflake and other allowlists trust.

# The fixed egress address. It lives outside the runtime switch, so switching the
# NAT gateway off and on never changes it. About 3.65 USD a month, idle or in use.
resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "cdebite-nat-egress"
  }

  lifecycle {
    prevent_destroy = true
  }
}

# About 0.052 USD per hour (plus 0.052 USD per GB processed) while it exists,
# so it only exists while the runtime is on.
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

# Flow log on the NAT gateway itself: shows each connection leaving through my
# Elastic IP. It comes and goes with the NAT gateway.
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
