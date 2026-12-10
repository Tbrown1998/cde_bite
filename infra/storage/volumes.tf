# Data volume for the Airflow host, outside the runtime switch. The host runs as an Auto
# Scaling group of one on Spot, so an instance can disappear at any time; its data
# can't. At boot, the host finds its volume by Name tag and attaches it.
#
# A volume lives in one Availability Zone, so it must be in the host's AZ (the
# network stack's host subnet, same AZ as the NAT gateway).

resource "aws_ebs_volume" "data" {
  for_each = var.volumes

  availability_zone = local.network.host_availability_zone
  type              = "gp3" # 3,000 IOPS and 125 MB/s included at no extra cost
  size              = each.value.size_gb
  encrypted         = true
  kms_key_id        = aws_kms_key.data.arn
  final_snapshot    = true # if I ever destroy it from my laptop, AWS keeps a last snapshot

  tags = {
    Name      = each.value.name
    Component = each.key
    Purpose   = each.value.purpose
  }

  lifecycle {
    prevent_destroy = true
  }
}
