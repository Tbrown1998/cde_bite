# The external stage over my landing bucket. Files stay in S3; Snowflake reads them
# through the storage integration when LOADER runs LIST or COPY INTO.
#
# It needs the landing role to trust Snowflake's AWS user (snowflake_iam_user_arn in
# infra/aws/terraform.tfvars), which CI applies just before this stack.

resource "snowflake_stage_external_s3" "landing" {
  database            = snowflake_database.this["RAW"].name
  schema              = snowflake_schema.this["RAW_LANDING"].name
  name                = "LANDING_FILES"
  url                 = "s3://${local.storage.landing_bucket}/"
  storage_integration = snowflake_storage_integration_aws.landing.name
  comment             = "Every file my dlt pipelines land, read-only. ${local.managed}"
}

# Only LOADER may read the stage. TRANSFORMER and REPORTER work from bronze tables.
resource "snowflake_grant_privileges_to_account_role" "loader_stage" {
  account_role_name = snowflake_account_role.this["LOADER"].name
  privileges        = ["USAGE"]

  on_schema_object {
    object_type = "STAGE"
    object_name = snowflake_stage_external_s3.landing.fully_qualified_name
  }
}
