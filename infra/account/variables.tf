variable "region" {
  description = "Everything lives in Frankfurt, next to the source bucket."
  type        = string
  default     = "eu-central-1"
}

variable "cost_allocation_tags" {
  description = "Tag keys that become columns in Cost Explorer and billing reports."
  type        = set(string)
  default     = ["Project", "Environment", "Component"]
}

variable "monthly_budget_usd" {
  description = "Monthly spend (USD) the budget alerts are measured against."
  type        = number
  default     = 15
}
