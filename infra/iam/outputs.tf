# The host stack and the Snowflake stack read these through terraform_remote_state.

output "airflow_host_role_arn" {
  description = "Also the identity Snowflake trusts for workload identity federation (ALTER USER ... WORKLOAD_IDENTITY)."
  value       = aws_iam_role.airflow_host.arn
}

output "airflow_instance_profile" {
  description = "Instance profile name for the Airflow host's launch template."
  value       = aws_iam_instance_profile.airflow_host.name
}

output "snowflake_role_arn" {
  description = "STORAGE_AWS_ROLE_ARN for the Snowflake storage integration."
  value       = aws_iam_role.snowflake.arn
}

output "snowflake_external_id" {
  description = "STORAGE_AWS_EXTERNAL_ID for the Snowflake storage integration. Not a secret, but no need to publish it."
  value       = random_uuid.snowflake_external_id.result
  sensitive   = true
}
