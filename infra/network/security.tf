# Security groups for the hosts. They are created here, with the network, so the
# whole traffic picture lives in one place; the host stacks only attach them.
#
# Rules point at other security groups, not IP ranges, wherever both ends are mine.
# No security group in this VPC allows inbound traffic from the internet. I reach
# the Airflow and Airbyte UIs through SSM Session Manager port forwarding, which
# needs no inbound rule at all: the SSM agent on the host dials out over 443.
#
# DNS (Route 53 Resolver), the instance metadata service and Amazon Time Sync use
# link-local addresses that security groups don't filter, so they need no rules.

# The VPC's default security group: no rules at all, so anything accidentally
# launched without a security group of its own can't talk to anything.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "cdebite-default-unused"
  }
}

resource "aws_security_group" "airflow_host" {
  # checkov:skip=CKV2_AWS_5:Attached to the Airflow host by the host stack
  name        = "cdebite-airflow-host"
  description = "Airflow host: no inbound, outbound HTTPS and the Airbyte API"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "cdebite-airflow-host"
  }
}

resource "aws_security_group" "airbyte_host" {
  # checkov:skip=CKV2_AWS_5:Attached to the Airbyte host by the host stack
  name        = "cdebite-airbyte-host"
  description = "Airbyte host: API only from Airflow, outbound HTTPS and Postgres"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "cdebite-airbyte-host"
  }
}

# ---- Airflow host ----

# Snowflake, ECR, Docker Hub, SSM, Slack, GitHub and S3 (through the gateway endpoint).
# These services have no fixed IP ranges I could list, so the port is the limit.
resource "aws_vpc_security_group_egress_rule" "airflow_https" {
  security_group_id = aws_security_group.airflow_host.id
  description       = "HTTPS to AWS APIs, Snowflake, registries and Slack"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = {
    Name = "airflow-out-https"
  }
}

resource "aws_vpc_security_group_egress_rule" "airflow_to_airbyte" {
  security_group_id            = aws_security_group.airflow_host.id
  description                  = "Airflow triggers and watches Airbyte syncs"
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
  referenced_security_group_id = aws_security_group.airbyte_host.id

  tags = {
    Name = "airflow-out-airbyte-api"
  }
}

# ---- Airbyte host ----

resource "aws_vpc_security_group_ingress_rule" "airbyte_from_airflow" {
  security_group_id            = aws_security_group.airbyte_host.id
  description                  = "Airbyte API, from the Airflow host only"
  ip_protocol                  = "tcp"
  from_port                    = 8000
  to_port                      = 8000
  referenced_security_group_id = aws_security_group.airflow_host.id

  tags = {
    Name = "airbyte-in-from-airflow"
  }
}

resource "aws_vpc_security_group_egress_rule" "airbyte_https" {
  security_group_id = aws_security_group.airbyte_host.id
  description       = "HTTPS to Google Sheets, S3, ECR, Docker Hub and SSM"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = {
    Name = "airbyte-out-https"
  }
}

# Supabase's pooler has no fixed IP range, so the port is the limit here too.
resource "aws_vpc_security_group_egress_rule" "airbyte_postgres" {
  security_group_id = aws_security_group.airbyte_host.id
  description       = "Postgres to the Supabase session pooler"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = "0.0.0.0/0"

  tags = {
    Name = "airbyte-out-postgres"
  }
}
