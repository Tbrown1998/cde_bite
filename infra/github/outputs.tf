output "repo_url" {
  value = github_repository.this.html_url
}

output "ruleset_id" {
  description = "ID of protect-main, handy for gh api calls."
  value       = github_repository_ruleset.protect_main.ruleset_id
}
