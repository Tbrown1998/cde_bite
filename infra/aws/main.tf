# Everything I run in AWS, applied by CI after my approval. Each module is one part:
#
#   account   account-wide guardrails, Access Analyzer, cost tags, the monthly budget
#   network   private VPC, regional NAT gateway with a fixed Elastic IP, S3 endpoint, flow logs
#   storage   data key, landing and ops buckets, ECR repository, the Airflow data volume
#   iam       roles my workloads run as (Airflow host, Snowflake's landing role)
#   host      the Airflow host: a Spot Auto Scaling group of one running the release image
#
# infra/runtime.json is the runtime switch: off removes the NAT gateway and the host and
# keeps everything that holds data.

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
