# What each instance boots with: Amazon Linux 2023 on Graviton (arm64; my image is built for
# both platforms), the host role, the host security group, IMDSv2 only, and a cloud-init
# script that installs the boot service. The boot service (files/) does the real work on
# every boot: attach the data volume, pull the release image, start Compose. A second
# service watches for Spot interruption notices.

locals {
  # Non-secret settings for files/cdebite-host.sh. The host reads its secrets from SSM at
  # run time with its own role; nothing secret ever goes into user data.
  host_env = <<-EOT
    AWS_REGION=${var.region}
    VOLUME_NAME=${local.storage.volume_names["airflow"]}
    DATA_DIR=/data
    APP_DIR=/opt/cdebite
    IMAGE=${local.image}
    REGISTRY=${local.registry}
    OPS_BUCKET=${local.storage.ops_bucket}
    LANDING_BUCKET_URL=s3://${local.storage.landing_bucket}
    SSM_PREFIX=${var.ssm_prefix}
    SNOWFLAKE_ACCOUNT=${var.snowflake_account}
    SNOWFLAKE_USER=${local.snowflake.airflow_user}
    SNOWFLAKE_WAREHOUSE=${local.snowflake.warehouse}
    SLACK_ALERTS=${var.slack_alerts}
    COMPOSE_VERSION=${var.compose_version}
    COMPOSE_SHA256=${var.compose_sha256}
    SWAP_GB=${var.swap_gb}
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
    # --no-block: cloud-init finishes, and the boot service carries on (and retries) under systemd.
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
  name        = var.name
  description = "Airflow host: AL2023 arm64, private, IMDSv2, release ${var.image_tag == "" ? "(none yet)" : var.image_tag}"

  # The newest Amazon Linux 2023 AMI, looked up by EC2 at every launch, so each new instance
  # starts fully patched and the template never drifts.
  image_id               = "resolve:ssm:${var.ami_parameter}"
  update_default_version = true
  user_data              = base64encode(local.user_data)
  ebs_optimized          = true

  iam_instance_profile {
    name = local.iam.airflow_instance_profile
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = false
    delete_on_termination       = true
    security_groups             = [local.network.airflow_host_security_group_id]
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 2          # one extra hop for Docker's bridge network
    http_protocol_ipv6          = "disabled"
    instance_metadata_tags      = "disabled"
  }

  # The instance's own disk: OS, Docker images, dlt's scratch folder. Nothing on it needs
  # to survive, so it goes with the instance. Encrypted by the account default (aws/ebs):
  # Auto Scaling can use that key without a key policy change.
  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      volume_size           = var.root_volume_gb
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  monitoring {
    enabled = false # basic 5-minute metrics are free; detailed monitoring isn't
  }

  dynamic "tag_specifications" {
    for_each = toset(["instance", "volume", "network-interface"])

    content {
      resource_type = tag_specifications.value
      tags          = tag_specifications.value == "volume" ? merge(local.launch_tags, { Name = "${var.name}-root" }) : local.launch_tags
    }
  }

  lifecycle {
    precondition {
      condition     = length(local.user_data) < 16384
      error_message = "User data is over EC2's 16 KB limit."
    }
  }
}
