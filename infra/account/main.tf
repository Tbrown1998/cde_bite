# Account-wide guardrails. All free. Applied by CI after my approval; CI can
# create and update these but its role has no permission to remove them.

# No bucket in this account can be made public, whatever its own settings say.
resource "aws_s3_account_public_access_block" "this" {
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Every new EBS volume and snapshot in Frankfurt is encrypted, even if a
# resource forgets to ask (AWS managed key aws/ebs unless a resource names another).
resource "aws_ebs_encryption_by_default" "this" {
  enabled = true
}

# IAM Access Analyzer (external access, free) flags any bucket, key or role in
# this account that is shared outside it.
resource "aws_accessanalyzer_analyzer" "account" {
  analyzer_name = "cdebite-account"
  type          = "ACCOUNT"
}

# Turns my tag keys into cost columns, so Cost Explorer can split spend by
# project, environment and component. Free; data shows from activation onwards.
resource "aws_ce_cost_allocation_tag" "this" {
  for_each = var.cost_allocation_tags

  tag_key = each.key
  status  = "Active"
}

# ---- Cost guardrail -------------------------------------------------------------------

data "aws_caller_identity" "current" {}

# A monthly budget for the whole account (it only runs this project), so untagged costs
# count too. AWS Budgets checks spend about three times a day and emails me through the
# topic below: at 85 % and 100 % of the limit actually spent, and as soon as the forecast
# for the month goes over it. Free (the first two budgets in an account cost nothing).
resource "aws_budgets_budget" "monthly" {
  name         = "cdebite-monthly"
  budget_type  = "COST"
  limit_amount = format("%.1f", var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = {
      actual_50    = { type = "ACTUAL", threshold = 50 }
      actual_80    = { type = "ACTUAL", threshold = 80 }
      forecast_100 = { type = "FORECASTED", threshold = 100 }
    }

    content {
      comparison_operator       = "GREATER_THAN"
      notification_type         = notification.value.type
      threshold                 = notification.value.threshold
      threshold_type            = "PERCENTAGE"
      subscriber_sns_topic_arns = [aws_sns_topic.budget_alerts.arn]
    }
  }

  depends_on = [aws_sns_topic_policy.budget_alerts]
}

# Budget alerts go to this topic, and my email address subscribes to it by hand (AWS sends
# a confirmation link), so the address never sits in this public repo or in state.
resource "aws_sns_topic" "budget_alerts" {
  # checkov:skip=CKV_AWS_26:Budget alerts carry only spend figures; AWS Budgets can't publish to a topic encrypted with the AWS managed SNS key
  name = "cdebite-budget-alerts"
}

data "aws_iam_policy_document" "budget_alerts" {
  statement {
    sid       = "BudgetsPublish"
    actions   = ["SNS:Publish"]
    resources = [aws_sns_topic.budget_alerts.arn]

    principals {
      type        = "Service"
      identifiers = ["budgets.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:budgets::${data.aws_caller_identity.current.account_id}:*"]
    }
  }
}

resource "aws_sns_topic_policy" "budget_alerts" {
  arn    = aws_sns_topic.budget_alerts.arn
  policy = data.aws_iam_policy_document.budget_alerts.json
}
