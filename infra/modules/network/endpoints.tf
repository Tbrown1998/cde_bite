# Optional SSM interface endpoints (off by default: ~0.036 USD/hour while the runtime is on).

locals {
  ssm_services = local.runtime_enabled && var.ssm_interface_endpoints ? toset(["ssm", "ssmmessages", "ec2messages"]) : toset([])
}

resource "aws_security_group" "endpoints" {
  # checkov:skip=CKV2_AWS_5:Attached to the interface endpoints when they are on
  name        = "cdebite-vpc-endpoints"
  description = "Interface endpoints: HTTPS from my host only"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "cdebite-vpc-endpoints"
  }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_from_airflow" {
  security_group_id            = aws_security_group.endpoints.id
  description                  = "HTTPS from the Airflow host"
  ip_protocol                  = "tcp"
  from_port                    = 443
  to_port                      = 443
  referenced_security_group_id = aws_security_group.airflow_host.id

  tags = {
    Name = "endpoints-in-from-airflow"
  }
}

resource "aws_vpc_endpoint" "ssm" {
  for_each = local.ssm_services

  vpc_id              = aws_vpc.main.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private[local.host_subnet_az].id]
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true

  tags = {
    Name = "cdebite-${each.key}"
  }
}
