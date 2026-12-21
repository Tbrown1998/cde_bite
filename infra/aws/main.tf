# Everything I run in AWS, applied by CI after my approval.

locals {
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

  network = module.network
}

module "iam" {
  source    = "../modules/iam"
  providers = { aws = aws.iam }

  region                 = var.region
  storage                = module.storage
  snowflake_iam_user_arn = var.snowflake_iam_user_arn
}

module "host" {
  source    = "../modules/host"
  providers = { aws = aws.host }

  region          = var.region
  runtime_enabled = local.runtime_enabled
  image_tag       = var.image_tag
  network         = module.network
  storage         = module.storage
  iam             = module.iam
}
