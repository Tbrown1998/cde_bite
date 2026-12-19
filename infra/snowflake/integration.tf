# Snowflake reads my landing bucket through a storage integration: Snowflake's own AWS
# IAM user assumes cdebite-snowflake-landing (infra/modules/iam) with an external ID that only
# this integration knows. No AWS keys are stored in Snowflake.
#
# The role ARN and external ID come from the iam stack. After the first apply,
# `terraform output storage_aws_iam_user_arn` gives the AWS user Snowflake created
# for my account; it goes into snowflake_iam_user_arn in infra/aws/terraform.tfvars so the
# role trusts that user only.

resource "snowflake_storage_integration_aws" "landing" {
  name                      = "CDEBITE_LANDING_S3"
  enabled                   = true
  storage_provider          = "S3"
  storage_aws_role_arn      = local.iam.snowflake_role_arn
  storage_aws_external_id   = local.iam.snowflake_external_id
  storage_allowed_locations = ["s3://${local.storage.landing_bucket}/"]
  comment                   = "Read-only access to my landing bucket. ${local.managed}"
}
