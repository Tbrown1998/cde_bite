# landing: append-only raw files, current versions never expire so bronze can be reloaded.
# ops: Airflow DB dumps and logs, cleared by lifecycle rules.

module "landing_bucket" {
  source = "../private_bucket"

  name             = "cdebite-landing-${random_id.suffix.hex}"
  kms_key_arn      = aws_kms_key.data.arn
  vpc_endpoint_id  = var.s3_gateway_endpoint_id
  host_role_arn    = local.host_role_arn
  admin_principals = local.admin_principals
  append_only      = true
  noncurrent_days  = 90
}

module "ops_bucket" {
  source = "../private_bucket"

  name             = "cdebite-ops-${random_id.suffix.hex}"
  kms_key_arn      = aws_kms_key.data.arn
  vpc_endpoint_id  = var.s3_gateway_endpoint_id
  host_role_arn    = local.host_role_arn
  admin_principals = local.admin_principals
  expiration_days  = 30
  noncurrent_days  = 7
}
