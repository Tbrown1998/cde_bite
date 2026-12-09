# My private network: one VPC, private subnets only, no public subnets at all.
#
# A subnet is "public" only when its route table sends 0.0.0.0/0 to an internet
# gateway. None of mine do. The only route to the internet gateway sits in the
# route table AWS creates for the regional NAT gateway (nat.tf), so hosts can open
# connections out, and nothing on the internet can open a connection in.

locals {
  # The runtime switch, shared with the host stacks: one file in the repo decides
  # whether the NAT gateway (and later the hosts) exist. Off, I pay only for what
  # must persist: the Elastic IP, EBS volumes and storage.
  runtime_enabled = jsondecode(file("${path.module}/../runtime.json")).runtime_enabled

  host_subnet_az = var.nat_availability_zone
}

data "aws_caller_identity" "current" {}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true # needed for private DNS on interface endpoints

  tags = {
    Name = "cdebite-vpc"
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_subnet" "private" {
  for_each = var.private_subnets

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.key
  cidr_block              = each.value
  map_public_ip_on_launch = false # nothing launched here ever gets a public IP

  tags = {
    Name = "cdebite-private-${substr(each.key, -1, 1)}"
    Tier = "private"
  }
}

# The internet gateway is attached to the VPC, but no subnet route table points at it.
# Only the regional NAT gateway's own route table (created by AWS) uses it.
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "cdebite-igw"
  }
}

# One route table for every private subnet: the local VPC route, S3 through the
# gateway endpoint, and (only while the runtime is on) everything else through the NAT gateway.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "cdebite-private"
  }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# S3 gateway endpoint: free, always on. S3 traffic stays on the AWS network and
# never goes through (or pays for) the NAT gateway. Bucket policies can later
# require this endpoint with aws:SourceVpce.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]

  tags = {
    Name = "cdebite-s3-gateway"
  }
}
