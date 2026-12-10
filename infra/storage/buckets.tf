# Two buckets, both from modules/private_bucket: my data key by default, versioned,
# private, TLS only, host roles only through my VPC's S3 endpoint.
#
#   landing  Raw source files exactly as my dlt pipelines wrote them. Append-only:
#            the Airflow host can add files but nobody except my admin role can
#            delete them, and current files never expire, so bronze can always be reloaded.
#   ops      Operational files: nightly Postgres dumps of the Airflow database and logs.
#            Short-lived; lifecycle rules clear them out.

module "landing_bucket" {
  source = "./modules/private_bucket"

  name             = "cdebite-landing-${random_id.suffix.hex}"
  kms_key_arn      = aws_kms_key.data.arn
  vpc_endpoint_id  = local.network.s3_gateway_endpoint_id
  host_role_arns   = local.host_role_arns
  admin_principals = local.admin_principals
  append_only      = true
  noncurrent_days  = var.landing_noncurrent_days
}

module "ops_bucket" {
  source = "./modules/private_bucket"

  name             = "cdebite-ops-${random_id.suffix.hex}"
  kms_key_arn      = aws_kms_key.data.arn
  vpc_endpoint_id  = local.network.s3_gateway_endpoint_id
  host_role_arns   = local.host_role_arns
  admin_principals = local.admin_principals
  expiration_days  = var.ops_retention_days
  noncurrent_days  = 7
}
