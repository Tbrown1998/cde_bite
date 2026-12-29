# Airflow's database. It must sit in the host's AZ; the host finds it by its Name tag at boot.

resource "aws_ebs_volume" "airflow" {
  # checkov:skip=CKV_AWS_189:Encrypted with the key AWS keeps for EBS, which is free; the volume holds no source data
  availability_zone = var.volume_zone
  type              = "gp3"
  size              = 10
  encrypted         = true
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
