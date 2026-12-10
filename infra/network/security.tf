# Security group for the Airflow host. It is created here, with the network, so the
# whole traffic picture lives in one place; the host stack only attaches it.
#
# Rules point at other security groups, not IP ranges, wherever both ends are mine.
# No security group in this VPC allows inbound traffic from the internet. I reach
# the Airflow UI through SSM Session Manager port forwarding, which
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
  description = "Airflow host: no inbound, outbound HTTPS and Postgres"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "cdebite-airflow-host"
  }
}

# ---- Airflow host ----

# Snowflake, ECR, Docker Hub, SSM, Slack, GitHub, Google Sheets and S3 (through the gateway endpoint).
# These services have no fixed IP ranges I could list, so the port is the limit.
resource "aws_vpc_security_group_egress_rule" "airflow_https" {
  security_group_id = aws_security_group.airflow_host.id
  description       = "HTTPS to AWS APIs, Snowflake, Google Sheets, registries and Slack"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"

  tags = {
    Name = "airflow-out-https"
  }
}

# dlt on the Airflow host reads Supabase through its session pooler, which has no
# fixed IP range, so the port is the limit here too.
resource "aws_vpc_security_group_egress_rule" "airflow_postgres" {
  security_group_id = aws_security_group.airflow_host.id
  description       = "Postgres to the Supabase session pooler"
  ip_protocol       = "tcp"
  from_port         = 5432
  to_port           = 5432
  cidr_ipv4         = "0.0.0.0/0"

  tags = {
    Name = "airflow-out-postgres"
  }
}
