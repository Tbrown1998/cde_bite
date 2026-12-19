output "autoscaling_group" {
  description = "Find the current instance: aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names <this>"
  value       = aws_autoscaling_group.airflow.name
}

output "launch_template_id" {
  value = aws_launch_template.airflow.id
}

output "image" {
  description = "The release the host runs, or empty when none is named."
  value       = var.image_tag == "" ? "" : local.image
}

output "image_digest" {
  description = "Digest of the release in ECR (the same digest is on Docker Hub)."
  value       = one(data.aws_ecr_image.release[*].image_digest)
}

output "host_running" {
  description = "Whether the group wants an instance: runtime on and a release named."
  value       = local.host_count == 1
}
