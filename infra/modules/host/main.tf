# Private Airflow host. The image tag is the release; the data lives on the EBS volume.

data "aws_default_tags" "this" {}

locals {
  name = "cdebite-airflow-host"

  # Needs NAT to reach anything, and a release to run.
  host_count = var.runtime_enabled && var.image_tag != "" ? 1 : 0

  image = "${var.ecr_repository_url}:${var.image_tag}"

  # default_tags don't reach ASG launches. Component=airflow lets the host attach the volume.
  launch_tags = merge(data.aws_default_tags.this.tags, { Name = local.name })
}

# When the host is on, fail at plan time if the release isn't in ECR.
data "aws_ecr_image" "release" {
  count = local.host_count

  repository_name = split("/", var.ecr_repository_url)[1]
  image_tag       = var.image_tag
}
