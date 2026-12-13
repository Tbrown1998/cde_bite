# An Auto Scaling group of exactly one Spot instance, in the subnet (and so the AZ) where
# the data volume lives. It isn't here to scale: it replaces the instance by itself when Spot
# takes it back or it fails its health check, and its desired capacity is my on/off switch.

resource "aws_autoscaling_group" "airflow" {
  # checkov:skip=CKV2_AWS_15:No load balancer: nothing reaches the host from outside, and the UI goes through an SSM tunnel
  name                = var.name
  vpc_zone_identifier = [local.network.host_subnet_id]

  min_size         = local.host_count
  max_size         = 1
  desired_capacity = local.host_count

  health_check_type         = "EC2"
  health_check_grace_period = 300
  # One instance with a volume only one instance can hold: launching a replacement before
  # the old one is gone would leave the new one waiting for the volume, so no rebalancing.
  capacity_rebalance = false
  # Applying a switch-on waits until the instance is running.
  wait_for_capacity_timeout = "15m"

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = 0
      on_demand_percentage_above_base_capacity = 0 # Spot only
      # Picks the type with the most spare capacity at a low price: fewer interruptions
      # than "lowest-price", for about the same cost.
      spot_allocation_strategy = "price-capacity-optimized"
    }

    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.airflow.id
        version            = aws_launch_template.airflow.latest_version
      }

      # Several Graviton types with 2 vCPUs and 8 GiB, so one Spot pool running dry
      # doesn't stop the host from starting.
      dynamic "override" {
        for_each = var.instance_types

        content {
          instance_type = override.value
        }
      }
    }
  }

  # No instance_refresh block on purpose. A new release (or any launch template change)
  # applies to the next instance the group launches: the next time I switch the runtime on,
  # or straight away with `bash scripts/airflow-host.sh roll` while it runs. That keeps
  # every apply a plain group update, which never waits on or fails with a refresh.

  # The group's own tags (the instances get theirs from the launch template).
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
