# Airflow's data volume. Must sit in the host's AZ; the host attaches it by Name tag at boot.

resource "aws_ebs_volume" "data" {
  for_each = var.volumes

  availability_zone = local.network.host_availability_zone
  type              = "gp3"
  size              = each.value.size_gb
  encrypted         = true
  kms_key_id        = aws_kms_key.data.arn
  final_snapshot    = true

  tags = {
    Name      = each.value.name
    Component = each.key
    Purpose   = each.value.purpose
  }

  lifecycle {
    prevent_destroy = true
  }
}
