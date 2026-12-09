output "state_bucket" {
  description = "Goes into infra/backend.hcl."
  value       = aws_s3_bucket.state.bucket
}

output "state_kms_key_arn" {
  description = "Step 5 grants the CI roles use of this key."
  value       = aws_kms_key.state.arn
}

output "state_kms_alias" {
  value = aws_kms_alias.state.name
}
