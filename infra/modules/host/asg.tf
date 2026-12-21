# ASG of one Spot instance in the volume's AZ. Not for scaling: it replaces a lost instance,
# and desired capacity is the on/off switch.

resource "aws_autoscaling_group" "airflow" {
  # checkov:skip=CKV2_AWS_15:No load balancer: nothing reaches the host from outside, and the UI goes through an SSM tunnel
  name                = var.name
  vpc_zone_identifier = [local.network.host_subnet_id]

  min_size         = local.host_count
  max_size         = 1
  desired_capacity = local.host_count

  health_check_type         = "EC2"
  health_check_grace_period = 300
  # Only one instance can hold the volume, so no rebalancing.
  capacity_rebalance        = false
  wait_for_capacity_timeout = "15m"

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = 0
      on_demand_percentage_above_base_capacity = 0
      spot_allocation_strategy                 = "price-capacity-optimized"
    }

    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.airflow.id
        version            = aws_launch_template.airflow.latest_version
      }

      # Several Graviton types so one dry Spot pool doesn't block a start.
      dynamic "override" {
        for_each = var.instance_types

        content {
          instance_type = override.value
        }
      }
    }
  }

  # No instance_refresh on purpose: releases apply to the next launch, or now via
  # `scripts/airflow-host.sh roll`.

  # Instances get their tags from the launch template.
  dynamic "tag" {
    for_each = merge(data.aws_default_tags.this.tags, { Name = var.name })

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = false
    }
  }

  lifecycle {
    precondition {
      condition     = local.host_count == 0 || length(data.aws_ecr_image.release) == 1
      error_message = "image_tag must name an image in ECR before the host can start."
    }
  }
}
