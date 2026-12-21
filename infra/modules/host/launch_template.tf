# AL2023 on Graviton, IMDSv2 only. cloud-init installs the boot service in files/.

locals {
  # Non-secret only. Secrets come from SSM at run time.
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
    SNOWFLAKE_USER=${var.snowflake_user}
    SNOWFLAKE_WAREHOUSE=${var.snowflake_warehouse}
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

  # Latest AL2023 AMI resolved at every launch.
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
    http_tokens                 = "required"
    http_put_response_hop_limit = 2 # one extra hop for Docker's bridge network
    http_protocol_ipv6          = "disabled"
    instance_metadata_tags      = "disabled"
  }

  # Disposable root disk. aws/ebs default key, which Auto Scaling can use as is.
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
    enabled = false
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
