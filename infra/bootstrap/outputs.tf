output "state_bucket" {
  description = "Goes into infra/backend.hcl."
  value       = aws_s3_bucket.state.bucket
}

output "state_kms_key_arn" {
  description = "The CI roles need kms:Decrypt and kms:GenerateDataKey on this key to read and write state."
  value       = aws_kms_key.state.arn
}

output "state_kms_alias" {
  value = aws_kms_alias.state.name
}
