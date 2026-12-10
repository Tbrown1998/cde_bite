# Access roles. Each one gets exactly the databases, schemas and future objects its
# job needs. All three roll up to SYSADMIN, so as an admin I can still see and fix
# everything they own.
#
#   Role         Used by              Can
#   LOADER       Airflow (dlt loads)  read the landing stage, create and fill bronze and audit tables
#   TRANSFORMER  Airflow (dbt), me    read bronze and audit, build in PROD, DEV and CI
#   REPORTER     Power BI             read gold and audit

locals {
  roles = {
    LOADER      = "Loads landing files into bronze and writes load records."
    TRANSFORMER = "Reads bronze and builds silver and gold with dbt."
    REPORTER    = "Reads gold and the audit tables for reports."
  }

  # Database-level privileges, as role => database => privileges.
  database_grants = {
    LOADER = {
      RAW = ["USAGE"]
    }
    TRANSFORMER = {
      RAW  = ["USAGE"]
      PROD = ["USAGE", "CREATE SCHEMA"] # dbt packages such as Elementary add their own schema
      DEV  = ["USAGE", "CREATE SCHEMA"] # DBT_<name>
      CI   = ["USAGE", "CREATE SCHEMA"] # PR_<number>, dropped when the PR closes
    }
    REPORTER = {
      RAW  = ["USAGE"]
      PROD = ["USAGE"]
    }
  }

  # Schema-level privileges, as role => schema key (databases.tf) => privileges.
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
    REPORTER = {
      RAW_AUDIT = ["USAGE"]
      PROD_GOLD = ["USAGE"]
    }
  }

  # SELECT on tables and views created later in a schema, as role => schema key => object types.
  # Grants apply as each object is created, whoever creates it.
  future_reads = {
    TRANSFORMER = {
      RAW_BRONZE = ["TABLES"]
      RAW_AUDIT  = ["TABLES"]
    }
    REPORTER = {
      RAW_AUDIT = ["TABLES"]
      PROD_GOLD = ["TABLES", "VIEWS"]
    }
  }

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
