# Workload roles. All live under /cdebite/ and carry the workload boundary from infra/ci.

data "aws_caller_identity" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  boundary_arn = "arn:aws:iam::${local.account_id}:policy/cdebite-workload-boundary"
  ec2_arn      = "arn:aws:ec2:${var.region}:${local.account_id}"

  # The host can read exactly these. I save the values by hand, so they never reach the state.
  secret_arns = [
    for name in [
      "slack/alerts_webhook_url",
      "supabase/credentials",
      "google/sheets_sa_key",
      "google/sheet_ids",
      "bootcamp/aws_access_key_id",
      "bootcamp/aws_secret_access_key",
    ] : "arn:aws:ssm:${var.region}:${local.account_id}:parameter/cdebite/shared/${name}"
  ]
}

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    sid     = "Ec2Instances"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

# AmazonSSMManagedInstanceCore minus ssm:GetParameter(s) on "*".
data "aws_iam_policy_document" "session_manager" {
  # checkov:skip=CKV_AWS_108:No data read here; these SSM agent actions don't support resource-level permissions
  # checkov:skip=CKV_AWS_111:Agent status and inventory writes, which only accept "*"
  # checkov:skip=CKV_AWS_356:These SSM agent actions don't support resource-level permissions
  statement {
    sid = "SsmAgent"
    actions = [
      "ssm:DescribeAssociation",
      "ssm:GetDeployablePatchSnapshotForInstance",
      "ssm:GetDocument",
      "ssm:DescribeDocument",
      "ssm:GetManifest",
      "ssm:ListAssociations",
      "ssm:ListInstanceAssociations",
      "ssm:PutInventory",
      "ssm:PutComplianceItems",
      "ssm:PutConfigurePackageResult",
      "ssm:UpdateAssociationStatus",
      "ssm:UpdateInstanceAssociationStatus",
      "ssm:UpdateInstanceInformation",
    ]
    resources = ["*"]
  }

  statement {
    sid = "SessionChannels"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }

  statement {
    sid = "RunCommandMessages"
    actions = [
      "ec2messages:AcknowledgeMessage",
      "ec2messages:DeleteMessage",
      "ec2messages:FailMessage",
      "ec2messages:GetEndpoint",
      "ec2messages:GetMessages",
      "ec2messages:SendReply",
    ]
    resources = ["*"]
  }
}
