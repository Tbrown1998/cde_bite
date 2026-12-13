# My production Airflow host: one private EC2 instance that runs the published pipeline
# image with Docker Compose, as an Auto Scaling group of one on Spot.
#
#   - No public IP, no inbound rule, no SSH key. I reach it with Session Manager (the SSM
#     agent dials out) and open the Airflow UI through an SSM port-forwarding tunnel.
#   - The instance is disposable. Airflow's database, secrets and logs live on the EBS data
#     volume from infra/storage, which every new instance attaches at boot.
#   - The image is the release: image_tag in terraform.tfvars names one ECR image (the
#     first 12 characters of its Git commit). The next instance the group launches runs it.
#   - infra/runtime.json switches it on and off with the NAT gateway. Off, the group keeps
#     zero instances and costs nothing; the volume and everything in S3 stay.

data "aws_default_tags" "this" {}

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "network/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "storage" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "storage/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "iam" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "iam/terraform.tfstate"
    region = var.region
  }
}

data "terraform_remote_state" "snowflake" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "snowflake/terraform.tfstate"
    region = var.region
  }
}

locals {
  network   = data.terraform_remote_state.network.outputs
  storage   = data.terraform_remote_state.storage.outputs
  iam       = data.terraform_remote_state.iam.outputs
  snowflake = data.terraform_remote_state.snowflake.outputs

  # The same switch as the NAT gateway. Without NAT the host couldn't reach ECR's API,
  # Snowflake or its sources, so it only runs while the runtime is on, and only once a
  # release is named.
  runtime_enabled = jsondecode(file("${path.module}/../runtime.json")).runtime_enabled
  host_count      = local.runtime_enabled && var.image_tag != "" ? 1 : 0

  ecr_repository_url = local.storage.ecr_repository_url
  registry           = split("/", local.ecr_repository_url)[0]
  ecr_repository     = split("/", local.ecr_repository_url)[1]
  image              = "${local.ecr_repository_url}:${var.image_tag}"

  # The tags every instance, root volume and network interface carries. The provider's
  # default_tags don't reach things an Auto Scaling group launches, so they go into the
  # launch template. Component=airflow on the instance is what lets the host role attach
  # the data volume (infra/iam).
  launch_tags = merge(data.aws_default_tags.this.tags, { Name = var.name })
}

# A release must exist in ECR before the host may use it: the plan fails here, not the boot.
data "aws_ecr_image" "release" {
  count = var.image_tag != "" ? 1 : 0

  repository_name = local.ecr_repository
  image_tag       = var.image_tag
}
