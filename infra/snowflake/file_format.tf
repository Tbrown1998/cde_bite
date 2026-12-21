# Parquet format for INFER_SCHEMA and COPY INTO. use_logical_type keeps timestamps,
# dates and decimals typed instead of raw integers.

resource "snowflake_file_format_parquet" "landing" {
  database         = snowflake_database.this["RAW"].name
  schema           = snowflake_schema.this["RAW_LANDING"].name
  name             = "PARQUET_FILES"
  use_logical_type = "true"
  binary_as_text   = "false"
  comment          = "Parquet as dlt writes it, for INFER_SCHEMA and COPY INTO bronze. ${local.managed}"
}

resource "snowflake_grant_privileges_to_account_role" "loader_file_format" {
  account_role_name = snowflake_account_role.this["LOADER"].name
  privileges        = ["USAGE"]

  on_schema_object {
    object_type = "FILE FORMAT"
    object_name = snowflake_file_format_parquet.landing.fully_qualified_name
  }
}
