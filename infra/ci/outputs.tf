# infra/github reads these to set the Actions secrets.

output "plan_role_arn" {
  value = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  value = aws_iam_role.apply.arn
}

output "image_role_arn" {
  value = aws_iam_role.image.arn
}

output "dbt_role_arn" {
  value = aws_iam_role.dbt.arn
}

output "oidc_subject_prefix" {
  description = "Start of every token subject the roles accept. Must match what GitHub sends."
  value       = local.sub_prefix
}

output "workload_boundary_arn" {
  description = "Permissions boundary every role in infra/modules/iam must carry."
  value       = aws_iam_policy.workload_boundary.arn
}
