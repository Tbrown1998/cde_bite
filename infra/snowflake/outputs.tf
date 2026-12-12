output "warehouse" {
  value = snowflake_warehouse.main.name
}

output "databases" {
  value = { for k, db in snowflake_database.this : k => db.name }
}

output "roles" {
  value = [for r in snowflake_account_role.this : r.name]
}

output "airflow_user" {
  description = "Snowflake user the Airflow host signs in as (workload identity)."
  value       = snowflake_service_user.airflow_host.name
}

output "ci_dbt_user" {
  description = "Snowflake user pull request dbt builds sign in as (workload identity)."
  value       = snowflake_service_user.ci_dbt.name
}

output "storage_integration" {
  value = snowflake_storage_integration_aws.landing.name
}

output "storage_aws_iam_user_arn" {
  description = "The AWS IAM user Snowflake uses for my storage integration. Goes into snowflake_iam_user_arn in infra/iam/terraform.tfvars."
  value       = snowflake_storage_integration_aws.landing.describe_output[0].iam_user_arn
}

output "landing_stage" {
  value = snowflake_stage_external_s3.landing.fully_qualified_name
}
