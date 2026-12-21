# No inbound rules anywhere: the UI goes through an SSM tunnel. DNS, IMDS and time sync are
# link-local and not filtered by security groups.

# Strip all rules from the default SG.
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

# These services have no fixed IP ranges, so the port is the limit.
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

# Supabase session pooler, no fixed IP range either.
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
