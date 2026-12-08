output "project_id" {
  value = google_project.this.project_id
}

output "service_account_email" {
  description = "Share each of the 4 sheets with this address as Viewer."
  value       = google_service_account.sheets_reader.email
}
