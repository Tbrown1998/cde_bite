# Everything I run in AWS, applied by CI after my approval.

locals {
  # My on/off switch. Off means no NAT gateway and no host, so almost no cost.
  runtime_enabled = jsondecode(file("${path.module}/../runtime.json")).runtime_enabled
}

module "account" {
  source    = "../modules/account"
  providers = { aws = aws.account }
}

module "network" {
  source    = "../modules/network"
  providers = { aws = aws.network }

  region          = var.region
  runtime_enabled = local.runtime_enabled
}

module "storage" {
  source    = "../modules/storage"
  providers = { aws = aws.storage }

  s3_gateway_endpoint_id = module.network.s3_gateway_endpoint_id
  volume_zone            = module.network.host_availability_zone
}

module "iam" {
  source    = "../modules/iam"
  providers = { aws = aws.iam }

  region                 = var.region
  snowflake_iam_user_arn = var.snowflake_iam_user_arn
  data_key_arn           = module.storage.data_key_arn
  landing_bucket_arn     = module.storage.landing_bucket_arn
  ops_bucket_arn         = module.storage.ops_bucket_arn
  ecr_repository_arn     = module.storage.ecr_repository_arn
}

module "host" {
  source    = "../modules/host"
  providers = { aws = aws.host }

  region             = var.region
  runtime_enabled    = local.runtime_enabled
  image_tag          = var.image_tag
  ecr_repository_url = module.storage.ecr_repository_url
  subnet_id          = module.network.host_subnet_id
  security_group_id  = module.network.airflow_host_security_group_id
  instance_profile   = module.iam.airflow_instance_profile
  volume_name        = module.storage.volume_name
  landing_bucket     = module.storage.landing_bucket
  ops_bucket         = module.storage.ops_bucket
}
