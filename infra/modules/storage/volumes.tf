# Airflow's database. It must sit in the host's AZ; the host finds it by its Name tag at boot.

resource "aws_ebs_volume" "airflow" {
  availability_zone = var.volume_zone
  type              = "gp3"
  size              = 10
  encrypted         = true
  kms_key_id        = aws_kms_key.data.arn
  final_snapshot    = true

  tags = {
    Name      = "cdebite-airflow-postgres"
    Component = "airflow" # the host may only attach volumes with this tag
    Purpose   = "Airflow metadata database (Postgres data directory)"
  }

  lifecycle {
    prevent_destroy = true
  }
}

# It used to be a for_each over one volume. Same volume, new name in the state.
moved {
  from = aws_ebs_volume.data["airflow"]
  to   = aws_ebs_volume.airflow
}
