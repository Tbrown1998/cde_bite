# AL2023 on Graviton, IMDSv2 only. cloud-init installs the boot service in files/.

locals {
  # Non-secret only. Secrets come from SSM at run time.
  host_env = <<-EOT
    AWS_REGION=${var.region}
    VOLUME_NAME=${var.volume_name}
    DATA_DIR=/data
    APP_DIR=/opt/cdebite
    IMAGE=${local.image}
    REGISTRY=${split("/", var.ecr_repository_url)[0]}
    OPS_BUCKET=${var.ops_bucket}
    LANDING_BUCKET_URL=s3://${var.landing_bucket}
    SSM_PREFIX=/cdebite/shared
    SNOWFLAKE_ACCOUNT=ZKFALNQ-WD90724
    SNOWFLAKE_USER=AIRFLOW_HOST
    SNOWFLAKE_WAREHOUSE=CDEBITE_WH
    SLACK_ALERTS=on
    COMPOSE_VERSION=v5.8.1
    COMPOSE_SHA256=e169103deb35aa6633a78eca0a2a0658275d573dd689a33c839c71badfa00cce
    SWAP_GB=4
  EOT

  cloud_config = {
    write_files = [
      {
        path        = "/etc/cdebite/host.env"
        permissions = "0644"
        content     = local.host_env
      },
      {
        path        = "/usr/local/sbin/cdebite-host"
        permissions = "0755"
        encoding    = "gz+b64"
        content     = base64gzip(file("${path.module}/files/cdebite-host.sh"))
      },
      {
        path    = "/etc/systemd/system/cdebite.service"
        content = file("${path.module}/files/cdebite.service")
      },
      {
        path    = "/etc/systemd/system/cdebite-backup.service"
        content = file("${path.module}/files/cdebite-backup.service")
      },
      {
        path    = "/etc/systemd/system/cdebite-backup.timer"
        content = file("${path.module}/files/cdebite-backup.timer")
      },
      {
        path    = "/etc/systemd/system/cdebite-spot-watch.service"
        content = file("${path.module}/files/cdebite-spot-watch.service")
      },
    ]
    runcmd = [
      ["systemctl", "daemon-reload"],
      ["systemctl", "enable", "cdebite.service", "cdebite-backup.timer", "cdebite-spot-watch.service"],
      ["systemctl", "start", "--no-block", "cdebite.service", "cdebite-backup.timer", "cdebite-spot-watch.service"],
    ]
  }

  user_data = "#cloud-config\n${yamlencode(local.cloud_config)}"
}

resource "aws_launch_template" "airflow" {
  # checkov:skip=CKV_AWS_341:Hop limit 2 lets the containers on this host reach IMDSv2 for the instance role; IMDSv2 tokens stay required
  name        = local.name
  description = "Airflow host: AL2023 arm64, private, IMDSv2, release ${var.image_tag == "" ? "(none yet)" : var.image_tag}"

  # Latest AL2023 AMI resolved at every launch.
  image_id               = "resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
  update_default_version = true
  user_data              = base64encode(local.user_data)
  ebs_optimized          = true

  iam_instance_profile {
    name = var.instance_profile
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    delete_on_termination       = true
    security_groups             = [var.security_group_id]
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # one extra hop for Docker's bridge network
    http_protocol_ipv6          = "disabled"
    instance_metadata_tags      = "disabled"
  }

  # Disposable root disk. aws/ebs default key, which Auto Scaling can use as is.
  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size           = 30
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = false
  }

  dynamic "tag_specifications" {
    for_each = toset(["instance", "volume", "network-interface"])

    content {
      resource_type = tag_specifications.value
      tags          = tag_specifications.value == "volume" ? merge(local.launch_tags, { Name = "${local.name}-root" }) : local.launch_tags
    }
  }

  lifecycle {
    precondition {
      condition     = length(local.user_data) < 16384
      error_message = "User data is over EC2's 16 KB limit."
    }
  }
}
