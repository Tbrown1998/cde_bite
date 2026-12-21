# Storage integration for landing. After the first apply, put the storage_aws_iam_user_arn
# output into snowflake_iam_user_arn in infra/aws/terraform.tfvars so the role trusts only it.

resource "snowflake_storage_integration_aws" "landing" {
  name                      = "CDEBITE_LANDING_S3"
  enabled                   = true
  storage_provider          = "S3"
  storage_aws_role_arn      = local.iam.snowflake_role_arn
  storage_aws_external_id   = local.iam.snowflake_external_id
  storage_allowed_locations = ["s3://${local.storage.landing_bucket}/"]
  comment                   = "Read-only access to my landing bucket. ${local.managed}"
}
