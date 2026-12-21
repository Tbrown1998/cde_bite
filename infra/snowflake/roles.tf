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

  database_grants = {
    LOADER = {
      RAW = ["USAGE"]
    }
    TRANSFORMER = {
      RAW  = ["USAGE"]
      PROD = ["USAGE", "CREATE SCHEMA"] # Elementary adds its own schema
      DEV  = ["USAGE", "CREATE SCHEMA"]
    }
    CI_TRANSFORMER = {
      RAW  = ["USAGE"]
      PROD = ["USAGE"] # dbt --defer
      CI   = ["USAGE", "CREATE SCHEMA"]
    }
    REPORTER = {
      RAW  = ["USAGE"]
      PROD = ["USAGE"]
    }
  }

  schema_grants = {
    LOADER = {
      RAW_LANDING = ["USAGE"]
      RAW_BRONZE  = ["USAGE", "CREATE TABLE"]
      RAW_AUDIT   = ["USAGE", "CREATE TABLE"]
    }
    TRANSFORMER = {
      RAW_BRONZE  = ["USAGE"]
      RAW_AUDIT   = ["USAGE"]
      PROD_SILVER = ["USAGE", "CREATE TABLE", "CREATE VIEW"]
      PROD_GOLD   = ["USAGE", "CREATE TABLE", "CREATE VIEW"]
    }
    CI_TRANSFORMER = {
      RAW_BRONZE  = ["USAGE"]
      RAW_AUDIT   = ["USAGE"]
      PROD_SILVER = ["USAGE"]
      PROD_GOLD   = ["USAGE"]
    }
    REPORTER = {
      RAW_AUDIT = ["USAGE"]
      PROD_GOLD = ["USAGE"]
    }
  }

  # Future grants apply whoever creates the object.
  future_reads = {
    TRANSFORMER = {
      RAW_BRONZE = ["TABLES"]
      RAW_AUDIT  = ["TABLES"]
    }
    CI_TRANSFORMER = local.ci_reads
    REPORTER = {
      RAW_AUDIT = ["TABLES"]
      PROD_GOLD = ["TABLES", "VIEWS"]
    }
  }

  ci_reads = {
    RAW_BRONZE  = ["TABLES"]
    RAW_AUDIT   = ["TABLES"]
    PROD_SILVER = ["TABLES"]
    PROD_GOLD   = ["TABLES", "VIEWS"]
  }

  # Future grants miss objects that already existed when CI_TRANSFORMER was added.
  existing_read_list = merge([
    for schema, types in local.ci_reads : {
      for type in types : "CI_TRANSFORMER/${schema}/${type}" => { role = "CI_TRANSFORMER", schema = schema, type = type }
    }
  ]...)

  database_grant_list = merge([
    for role, dbs in local.database_grants : {
      for db, privileges in dbs : "${role}/${db}" => { role = role, database = db, privileges = privileges }
    }
  ]...)

  schema_grant_list = merge([
    for role, schemas in local.schema_grants : {
      for schema, privileges in schemas : "${role}/${schema}" => { role = role, schema = schema, privileges = privileges }
    }
  ]...)

  future_read_list = merge([
    for role, schemas in local.future_reads : merge([
      for schema, types in schemas : {
        for type in types : "${role}/${schema}/${type}" => { role = role, schema = schema, type = type }
      }
    ]...)
  ]...)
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
  for_each = local.database_grant_list

  account_role_name = snowflake_account_role.this[each.value.role].name
  privileges        = each.value.privileges

  on_account_object {
    object_type = "DATABASE"
    object_name = snowflake_database.this[each.value.database].name
  }
}

resource "snowflake_grant_privileges_to_account_role" "schema" {
  for_each = local.schema_grant_list

  account_role_name = snowflake_account_role.this[each.value.role].name
  privileges        = each.value.privileges

  on_schema {
    schema_name = snowflake_schema.this[each.value.schema].fully_qualified_name
  }
}

resource "snowflake_grant_privileges_to_account_role" "future_reads" {
  for_each = local.future_read_list

  account_role_name = snowflake_account_role.this[each.value.role].name
  privileges        = ["SELECT"]

  on_schema_object {
    future {
      object_type_plural = each.value.type
      in_schema          = snowflake_schema.this[each.value.schema].fully_qualified_name
    }
  }
}

resource "snowflake_grant_privileges_to_account_role" "existing_reads" {
  for_each = local.existing_read_list

  account_role_name = snowflake_account_role.this[each.value.role].name
  privileges        = ["SELECT"]

  on_schema_object {
    all {
      object_type_plural = each.value.type
      in_schema          = snowflake_schema.this[each.value.schema].fully_qualified_name
    }
  }
}
