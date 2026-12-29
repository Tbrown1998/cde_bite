output "data_key_arn" {
  value = aws_kms_key.data.arn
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

output "volume_name" {
  description = "Name tag the host uses to find its data volume."
  value       = aws_ebs_volume.airflow.tags["Name"]
}
