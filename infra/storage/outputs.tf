# infra/iam, the host stack and the Snowflake stack read these through terraform_remote_state.

output "data_key_arn" {
  value = aws_kms_key.data.arn
}

output "data_key_alias" {
  value = aws_kms_alias.data.name
}

output "landing_bucket" {
  value = module.landing_bucket.id
}

output "landing_bucket_arn" {
  value = module.landing_bucket.arn
}

output "ops_bucket" {
  value = module.ops_bucket.id
}

output "ops_bucket_arn" {
  value = module.ops_bucket.arn
}

output "ecr_repository_url" {
  value = aws_ecr_repository.airflow.repository_url
}

output "ecr_repository_arn" {
  value = aws_ecr_repository.airflow.arn
}

output "volume_ids" {
  description = "Data volume ID per host (airflow)."
  value       = { for k, v in aws_ebs_volume.data : k => v.id }
}

output "volume_names" {
  description = "Name tag the host looks for at boot."
  value       = { for k, v in aws_ebs_volume.data : k => v.tags["Name"] }
}

output "availability_zone" {
  value = local.network.host_availability_zone
}
