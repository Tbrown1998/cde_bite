output "access_analyzer_arn" {
  value = aws_accessanalyzer_analyzer.account.arn
}

output "budget_alerts_topic_arn" {
  description = "Subscribe my email to this topic once (see infra/README.md)."
  value       = aws_sns_topic.budget_alerts.arn
}
