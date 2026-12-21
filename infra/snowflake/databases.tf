# RAW (LANDING, BRONZE, AUDIT), PROD (SILVER, GOLD), DEV (DBT_<name>), CI (PR_<n>), ADMIN.
# DEV and CI are transient (no Time Travel or Fail-safe). All schemas use managed access,
# so only TERRAFORM grants on objects and every grant lives in roles.tf.

locals {
  databases = {
    RAW = {
      comment   = "Landing stage, bronze tables and load audit."
      transient = false
    }
    PROD = {
      comment   = "Silver and gold models from the production run."
      transient = false
    }
    DEV = {
      comment   = "My dbt development schemas (DBT_<name>). Transient."
      transient = true
    }
    CI = {
      comment   = "Short-lived dbt schemas for pull requests (PR_<number>). Transient."
      transient = true
    }
    ADMIN = {
      comment   = "Account plumbing: network rules."
      transient = false
    }
  }

  schemas = {
    RAW_LANDING = {
      database = "RAW"
      name     = "LANDING"
      comment  = "External stage over the landing bucket. No tables."
    }
    RAW_BRONZE = {
      database = "RAW"
      name     = "BRONZE"
      comment  = "Every landing file exactly as loaded, append-only."
    }
    RAW_AUDIT = {
      database = "RAW"
      name     = "AUDIT"
      comment  = "File load results and pipeline run records."
    }
    PROD_SILVER = {
      database = "PROD"
      name     = "SILVER"
      comment  = "Typed and cleaned models built by dbt."
    }
    PROD_GOLD = {
      database = "PROD"
      name     = "GOLD"
      comment  = "Star schema for reporting, built by dbt."
    }
    ADMIN_NETWORK = {
      database = "ADMIN"
      name     = "NETWORK"
      comment  = "Network rules used by network policies."
    }
  }
}

resource "snowflake_database" "this" {
  for_each = local.databases

  name                           = "CDEBITE_${each.key}"
  is_transient                   = each.value.transient
  data_retention_time_in_days    = each.value.transient ? 0 : 1
  drop_public_schema_on_creation = true
  comment                        = "${each.value.comment} ${local.managed}"
}

resource "snowflake_schema" "this" {
  for_each = local.schemas

  database            = snowflake_database.this[each.value.database].name
  name                = each.value.name
  with_managed_access = "true"
  comment             = "${each.value.comment} ${local.managed}"
}
