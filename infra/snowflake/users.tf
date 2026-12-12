# The Airflow host's Snowflake user. It signs in with workload identity federation:
# Snowflake checks that the request was signed by the cdebite-airflow-host IAM role,
# so there's no password or key to store, rotate or leak.
#
# Its network policy allows only my NAT gateway's Elastic IP. Even with a valid
# identity (or a token someone created for it), a login from anywhere else is refused.
#
# The policy is set on this user, not on the whole account: my own login (MFA) and the
# CI users come from addresses that change, and the CI users can only be reached
# through AWS roles that only GitHub Actions for my repo can assume.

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
  default_secondary_roles_option = "NONE" # each task runs as exactly one role
  network_policy                 = snowflake_network_policy.airflow_host.name

  default_workload_identity {
    aws {
      # Without the IAM path (/cdebite/): Snowflake reads the first segment after
      # "role/" as the role name, so a path would register the wrong name.
      arn = replace(local.iam.airflow_host_role_arn, "/:role\\/.*\\//", ":role/")
    }
  }
}

resource "snowflake_grant_account_role" "airflow_host" {
  for_each = toset(["LOADER", "TRANSFORMER"])

  role_name = snowflake_account_role.this[each.key].name
  user_name = snowflake_service_user.airflow_host.name
}

# Pull request dbt builds. GitHub Actions gets a short-lived OIDC session on the
# cdebite-github-dbt AWS role (pull requests from my own repo only, no AWS permissions),
# and Snowflake maps that role to this user. No network policy: GitHub's runner addresses
# change all the time, and the only way in is that role.
resource "snowflake_service_user" "ci_dbt" {
  name                           = "CI_DBT"
  comment                        = "Pull request dbt builds from GitHub Actions. Workload identity, no password. ${local.managed}"
  default_role                   = snowflake_account_role.this["CI_TRANSFORMER"].name
  default_warehouse              = snowflake_warehouse.main.name
  default_secondary_roles_option = "NONE"

  default_workload_identity {
    aws {
      # The CI roles have no IAM path, so the account ID comes from any of my role ARNs.
      arn = "arn:aws:iam::${split(":", local.iam.airflow_host_role_arn)[4]}:role/${var.ci_dbt_role_name}"
    }
  }
}

resource "snowflake_grant_account_role" "ci_dbt" {
  role_name = snowflake_account_role.this["CI_TRANSFORMER"].name
  user_name = snowflake_service_user.ci_dbt.name
}
