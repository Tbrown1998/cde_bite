# Workload roles. All live under /cdebite/ and carry the workload boundary from infra/ci.

data "aws_caller_identity" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  storage      = var.storage
  boundary_arn = "arn:aws:iam::${local.account_id}:policy/${var.workload_boundary_name}"
  ec2_arn      = "arn:aws:ec2:${var.region}:${local.account_id}"
  ssm_arn      = "arn:aws:ssm:${var.region}:${local.account_id}:parameter"

  secret_arns = [for p in var.airflow_secrets : "${local.ssm_arn}${var.ssm_prefix}/${p}"]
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
