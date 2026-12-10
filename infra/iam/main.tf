# The roles my workloads run as. Each one can do its own job and nothing else:
#
#   cdebite-airflow-host       Airflow EC2 host: pull its image, attach its Postgres
#                              volume, add dlt files to landing (never delete), write
#                              backups and logs, read its own secrets.
#   cdebite-snowflake-landing  Snowflake's storage integration: read landing, nothing else.
#
# Every role lives under the /cdebite/ path and carries the workload boundary from
# infra/ci, so CI can build these roles but can't grant them more than the boundary.

data "aws_caller_identity" "current" {}

data "terraform_remote_state" "storage" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "storage/terraform.tfstate"
    region = var.region
  }
}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  storage      = data.terraform_remote_state.storage.outputs
  boundary_arn = "arn:aws:iam::${local.account_id}:policy/${var.workload_boundary_name}"
  ec2_arn      = "arn:aws:ec2:${var.region}:${local.account_id}"
  ssm_arn      = "arn:aws:ssm:${var.region}:${local.account_id}:parameter"

  secret_arns = [for p in var.airflow_secrets : "${local.ssm_arn}${var.ssm_prefix}/${p}"]
}

# ---- Trust and Session Manager for the host ----

# Only EC2 in my account can hand this role to an instance.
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

# Session Manager: the SSM agent registers the host and opens the tunnel I use for
# the Airflow UI. This is AWS's AmazonSSMManagedInstanceCore without
# ssm:GetParameter(s) on "*": that managed policy would let the host read every
# parameter in the account. The host's own policy names the parameters it may read.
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
