# What each CI role may do. The ceiling for all of them is boundary.tf.

# ---- plan: read every stack's state, write nothing ----
# CI plans run with -lock=false, so the plan role never writes a lock file.

data "aws_iam_policy_document" "plan_state" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }

  statement {
    sid       = "ReadEveryStackState"
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/*/terraform.tfstate"]
  }

  statement {
    sid       = "DecryptState"
    actions   = ["kms:Decrypt"]
    resources = [local.state_key_arn]
  }
}

resource "aws_iam_role_policy" "plan_state" {
  name   = "read-terraform-state"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan_state.json
}

# ---- apply: read and write state for the stacks CI applies, plus each stack's own actions ----

data "aws_iam_policy_document" "apply_state" {
  statement {
    sid       = "ListStateBucket"
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }

  statement {
    sid       = "ReadWriteAppliedStacksState"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = [for stack in var.apply_stacks : "${local.bucket_arn}/${stack}/terraform.tfstate"]
  }

  # S3 native locking: create the .tflock object, read it, delete it when done.
  statement {
    sid       = "LockAppliedStacks"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for stack in var.apply_stacks : "${local.bucket_arn}/${stack}/terraform.tfstate.tflock"]
  }

  # Decrypt to read, GenerateDataKey to write. The bucket's default encryption does the rest.
  statement {
    sid       = "UseStateKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [local.state_key_arn]
  }
}

resource "aws_iam_role_policy" "apply_state" {
  name   = "write-terraform-state"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_state.json
}

# infra/account: account-wide guardrails. Create and update only; CI can't remove them.
data "aws_iam_policy_document" "apply_account" {
  # Account-level settings have no resource ARN, so AWS only accepts "*" here.
  statement {
    sid = "AccountGuardrails"
    actions = [
      "s3:PutAccountPublicAccessBlock",
      "ec2:EnableEbsEncryptionByDefault",
      "ce:UpdateCostAllocationTagsStatus",
    ]
    resources = ["*"]
  }

  statement {
    sid = "AccessAnalyzer"
    actions = [
      "access-analyzer:CreateAnalyzer",
      "access-analyzer:TagResource",
      "access-analyzer:UntagResource",
    ]
    resources = ["arn:aws:access-analyzer:${var.region}:${local.account_id}:analyzer/cdebite-account"]
  }

  # Access Analyzer creates its service-linked role the first time.
  statement {
    sid       = "AccessAnalyzerServiceRole"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:aws:iam::${local.account_id}:role/aws-service-role/access-analyzer.amazonaws.com/*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["access-analyzer.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "apply_account" {
  name   = "stack-account"
  role   = aws_iam_role.apply.id
  policy = data.aws_iam_policy_document.apply_account.json
}

# ---- image: push the Airflow image to one ECR repository ----

data "aws_iam_policy_document" "image_push" {
  # The registry login token is account-wide; AWS only accepts "*" for it.
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushOneRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = ["arn:aws:ecr:${var.region}:${local.account_id}:repository/${var.ecr_repository_name}"]
  }
}

resource "aws_iam_role_policy" "image_push" {
  name   = "push-airflow-image"
  role   = aws_iam_role.image.id
  policy = data.aws_iam_policy_document.image_push.json
}
