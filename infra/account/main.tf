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
