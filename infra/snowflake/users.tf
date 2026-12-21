# Airflow host user: workload identity on the host's IAM role, and a network policy that
# only allows my NAT Elastic IP.

resource "snowflake_network_rule" "airflow_egress" {
  database   = snowflake_database.this["ADMIN"].name
  schema     = snowflake_schema.this["ADMIN_NETWORK"].name
  name       = "AIRFLOW_EGRESS_IP"
  type       = "IPV4"
  mode       = "INGRESS"
  value_list = [local.network.nat_egress_ip]
  comment    = "The NAT gateway's Elastic IP, where all my VPC traffic leaves AWS. ${local.managed}"
}

resource "snowflake_network_policy" "airflow_host" {
  name                      = "AIRFLOW_HOST_ONLY"
  allowed_network_rule_list = [snowflake_network_rule.airflow_egress.fully_qualified_name]
  comment                   = "Logins only from my VPC's egress IP. ${local.managed}"
}

resource "snowflake_service_user" "airflow_host" {
  name                           = "AIRFLOW_HOST"
  comment                        = "Airflow on my EC2 host: dlt loads and dbt builds. Workload identity, no password. ${local.managed}"
  default_role                   = snowflake_account_role.this["TRANSFORMER"].name
  default_warehouse              = snowflake_warehouse.main.name
  default_secondary_roles_option = "NONE"
  network_policy                 = snowflake_network_policy.airflow_host.name

  default_workload_identity {
    aws {
      # Snowflake reads the segment after "role/" as the name, so drop the IAM path.
      arn = replace(local.iam.airflow_host_role_arn, "/:role\\/.*\\//", ":role/")
    }
  }
}

resource "snowflake_grant_account_role" "airflow_host" {
  for_each = toset(["LOADER", "TRANSFORMER"])

  role_name = snowflake_account_role.this[each.key].name
  user_name = snowflake_service_user.airflow_host.name
}

# PR dbt builds. No network policy (runner IPs change); the only way in is the OIDC role.
resource "snowflake_service_user" "ci_dbt" {
  name                           = "CI_DBT"
  comment                        = "Pull request dbt builds from GitHub Actions. Workload identity, no password. ${local.managed}"
  default_role                   = snowflake_account_role.this["CI_TRANSFORMER"].name
  default_warehouse              = snowflake_warehouse.main.name
  default_secondary_roles_option = "NONE"

  default_workload_identity {
    aws {
      # CI roles have no IAM path.
      arn = "arn:aws:iam::${split(":", local.iam.airflow_host_role_arn)[4]}:role/${var.ci_dbt_role_name}"
    }
  }
}

resource "snowflake_grant_account_role" "ci_dbt" {
  role_name = snowflake_account_role.this["CI_TRANSFORMER"].name
  user_name = snowflake_service_user.ci_dbt.name
}
