# Access roles, all rolled up to SYSADMIN.
#   LOADER          landing stage, bronze, audit
#   TRANSFORMER     reads bronze/audit, builds PROD and DEV
#   CI_TRANSFORMER  reads bronze, audit, prod; builds in CI only
#   REPORTER        reads gold and audit

locals {
  roles = {
    LOADER         = "Loads landing files into bronze and writes load records."
    TRANSFORMER    = "Reads bronze and builds silver and gold with dbt."
    CI_TRANSFORMER = "Builds a pull request's changed dbt models in CDEBITE_CI, reading production for the rest."
    REPORTER       = "Reads gold and the audit tables for reports."
  }

  # Each key reads "who / where".
  database_grants = {
    "LOADER/RAW"          = ["USAGE"]
    "TRANSFORMER/RAW"     = ["USAGE"]
    "TRANSFORMER/PROD"    = ["USAGE", "CREATE SCHEMA"] # dbt adds TEST_FAILURES
    "TRANSFORMER/DEV"     = ["USAGE", "CREATE SCHEMA"]
    "CI_TRANSFORMER/RAW"  = ["USAGE"]
    "CI_TRANSFORMER/PROD" = ["USAGE"]
    "CI_TRANSFORMER/CI"   = ["USAGE", "CREATE SCHEMA"]
    "REPORTER/RAW"        = ["USAGE"]
    "REPORTER/PROD"       = ["USAGE"]
  }

  schema_grants = {
    "LOADER/RAW_LANDING"         = ["USAGE"]
    "LOADER/RAW_BRONZE"          = ["USAGE", "CREATE TABLE"]
    "LOADER/RAW_AUDIT"           = ["USAGE", "CREATE TABLE"]
    "TRANSFORMER/RAW_BRONZE"     = ["USAGE"]
    "TRANSFORMER/RAW_AUDIT"      = ["USAGE"]
    "TRANSFORMER/PROD_SILVER"    = ["USAGE", "CREATE TABLE", "CREATE VIEW"]
    "TRANSFORMER/PROD_GOLD"      = ["USAGE", "CREATE TABLE", "CREATE VIEW"]
    "CI_TRANSFORMER/RAW_BRONZE"  = ["USAGE"]
    "CI_TRANSFORMER/RAW_AUDIT"   = ["USAGE"]
    "CI_TRANSFORMER/PROD_SILVER" = ["USAGE"]
    "CI_TRANSFORMER/PROD_GOLD"   = ["USAGE"]
    "REPORTER/RAW_AUDIT"         = ["USAGE"]
    "REPORTER/PROD_GOLD"         = ["USAGE"]
  }

  # SELECT on everything made later, whoever makes it: "who / where / what".
  future_reads = toset([
    "TRANSFORMER/RAW_BRONZE/TABLES",
    "TRANSFORMER/RAW_AUDIT/TABLES",
    "CI_TRANSFORMER/RAW_BRONZE/TABLES",
    "CI_TRANSFORMER/RAW_AUDIT/TABLES",
    "CI_TRANSFORMER/PROD_SILVER/TABLES",
    "CI_TRANSFORMER/PROD_GOLD/TABLES",
    "CI_TRANSFORMER/PROD_GOLD/VIEWS",
    "REPORTER/RAW_AUDIT/TABLES",
    "REPORTER/PROD_GOLD/TABLES",
    "REPORTER/PROD_GOLD/VIEWS",
  ])

  # Future grants miss what already existed when CI_TRANSFORMER was added.
  existing_reads = toset([for key in local.future_reads : key if startswith(key, "CI_TRANSFORMER/")])
}

resource "snowflake_account_role" "this" {
  for_each = local.roles

  name    = each.key
  comment = "${each.value} ${local.managed}"
}

resource "snowflake_grant_account_role" "to_sysadmin" {
  for_each = snowflake_account_role.this

  role_name        = each.value.name
  parent_role_name = "SYSADMIN"
}

resource "snowflake_grant_privileges_to_account_role" "warehouse" {
  for_each = snowflake_account_role.this

  account_role_name = each.value.name
  privileges        = ["USAGE"]

  on_account_object {
    object_type = "WAREHOUSE"
    object_name = snowflake_warehouse.main.name
  }
}

resource "snowflake_grant_privileges_to_account_role" "database" {
  for_each = local.database_grants

  account_role_name = snowflake_account_role.this[split("/", each.key)[0]].name
  privileges        = each.value

  on_account_object {
    object_type = "DATABASE"
    object_name = snowflake_database.this[split("/", each.key)[1]].name
  }
}

resource "snowflake_grant_privileges_to_account_role" "schema" {
  for_each = local.schema_grants

  account_role_name = snowflake_account_role.this[split("/", each.key)[0]].name
  privileges        = each.value

  on_schema {
    schema_name = snowflake_schema.this[split("/", each.key)[1]].fully_qualified_name
  }
}

resource "snowflake_grant_privileges_to_account_role" "future_reads" {
  for_each = local.future_reads

  account_role_name = snowflake_account_role.this[split("/", each.key)[0]].name
  privileges        = ["SELECT"]

  on_schema_object {
    future {
      object_type_plural = split("/", each.key)[2]
      in_schema          = snowflake_schema.this[split("/", each.key)[1]].fully_qualified_name
    }
  }
}

resource "snowflake_grant_privileges_to_account_role" "existing_reads" {
  for_each = local.existing_reads

  account_role_name = snowflake_account_role.this[split("/", each.key)[0]].name
  privileges        = ["SELECT"]

  on_schema_object {
    all {
      object_type_plural = split("/", each.key)[2]
      in_schema          = snowflake_schema.this[split("/", each.key)[1]].fully_qualified_name
    }
  }
}
