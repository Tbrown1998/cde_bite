# Permissions boundary for every CI role. It only takes away; the roles' own policies grant.

data "aws_iam_policy_document" "ci_boundary" {
  # One broad Allow as the ceiling; the Denys below are the real limits.
  # checkov:skip=CKV_AWS_1:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_49:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_107:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_109:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_110:Boundary ceiling; IAM changes to CI itself are denied below
  # checkov:skip=CKV_AWS_111:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_356:Boundary ceiling, not a grant
  statement {
    sid       = "Ceiling"
    actions   = ["*"]
    resources = ["*"]
  }

  # Frankfurt only. Global services (IAM, STS, billing) are exempt.
  statement {
    sid    = "DenyOutsideFrankfurt"
    effect = "Deny"
    not_actions = [
      "iam:*",
      "sts:*",
      "ce:*",
      "budgets:*",
      "cur:*",
      "organizations:*",
      "support:*",
      "health:*",
      "cloudfront:*",
      "route53:*",
    ]
    resources = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }

  # Strip the data reads out of ReadOnlyAccess.
  statement {
    sid    = "DenyDataReadsOutsideState"
    effect = "Deny"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
    ]
    not_resources = ["${local.bucket_arn}/*"]
  }

  statement {
    sid    = "DenySecretReads"
    effect = "Deny"
    actions = [
      "ssm:GetParameter",
      "ssm:GetParameters",
      "ssm:GetParametersByPath",
      "ssm:GetParameterHistory",
    ]
    not_resources = ["arn:aws:ssm:*::parameter/aws/service/*"]
  }

  statement {
    sid    = "DenyOtherDataReads"
    effect = "Deny"
    actions = [
      "secretsmanager:GetSecretValue",
      "logs:GetLogEvents",
      "logs:FilterLogEvents",
      "logs:StartQuery",
      "logs:GetQueryResults",
      "athena:GetQueryResults",
      "dynamodb:GetItem",
      "dynamodb:BatchGetItem",
      "dynamodb:Query",
      "dynamodb:Scan",
      "ec2:GetPasswordData",
    ]
    resources = ["*"]
  }

  # CI can't change its own roles, this boundary or the OIDC provider.
  statement {
    sid         = "ProtectCiIdentity"
    effect      = "Deny"
    not_actions = ["iam:Get*", "iam:List*"]
    resources = concat(
      [for name in local.ci_role_names : "arn:aws:iam::${local.account_id}:role/${name}"],
      [
        "arn:aws:iam::${local.account_id}:policy/cdebite-ci-boundary",
        "arn:aws:iam::${local.account_id}:policy/cdebite-ci-stack-*",
        "arn:aws:iam::${local.account_id}:policy/cdebite-workload-boundary",
        "arn:aws:iam::${local.account_id}:oidc-provider/${local.oidc_host}",
      ],
    )
  }

  statement {
    sid       = "OnlyBoundedRoles"
    effect    = "Deny"
    actions   = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"]
    resources = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.workload_boundary.arn]
    }
  }

  statement {
    sid       = "KeepWorkloadBoundary"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }

  # CI builds workload roles but can never assume them.
  statement {
    sid       = "NeverAssumeWorkloadRoles"
    effect    = "Deny"
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::${local.account_id}:role${var.workload_role_path}*"]
  }

  statement {
    sid    = "DenyLongLivedCredentials"
    effect = "Deny"
    actions = [
      "iam:CreateUser",
      "iam:CreateAccessKey",
      "iam:UpdateAccessKey",
      "iam:CreateLoginProfile",
      "iam:UpdateLoginProfile",
      "iam:CreateServiceSpecificCredential",
      "iam:UploadSSHPublicKey",
      "iam:CreateOpenIDConnectProvider",
      "iam:CreateSAMLProvider",
    ]
    resources = ["*"]
  }

  # The state bucket and its key must survive any CI mistake.
  statement {
    sid    = "ProtectStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketOwnershipControls",
      "s3:DeleteObjectVersion",
    ]
    resources = [local.bucket_arn, "${local.bucket_arn}/*"]
  }

  statement {
    sid    = "ProtectStateKey"
    effect = "Deny"
    actions = [
      "kms:ScheduleKeyDeletion",
      "kms:DisableKey",
      "kms:DisableKeyRotation",
      "kms:PutKeyPolicy",
      "kms:CreateGrant",
    ]
    resources = [local.state_key_arn]
  }

  statement {
    sid       = "DenyAccountSettings"
    effect    = "Deny"
    actions   = ["account:*"]
    resources = ["*"]
  }
}

resource "aws_iam_policy" "ci_boundary" {
  name        = "cdebite-ci-boundary"
  description = "Upper limit for every GitHub Actions role: Frankfurt only, no data or secret reads, no changes to CI itself or the state store"
  policy      = data.aws_iam_policy_document.ci_boundary.json
}

# ---- Workload boundary: ceiling for every role CI creates ----

data "aws_iam_policy_document" "workload_boundary" {
  # checkov:skip=CKV_AWS_107:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_108:Boundary ceiling; the roles' own policies limit reads to named buckets and parameters
  # checkov:skip=CKV_AWS_109:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_111:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_356:Boundary ceiling, not a grant
  statement {
    sid = "Ceiling"
    actions = [
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetBucketLocation",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:ListMultipartUploadParts",
      "s3:PutObject",
      "s3:AbortMultipartUpload",
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKey",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:ReEncryptFrom",
      "kms:ReEncryptTo",
      "kms:CreateGrant",
      "ssm:GetParameter",
      "ssm:GetParameters",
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
      "ssmmessages:*",
      "ec2messages:*",
      "ec2:DescribeVolumes",
      "ec2:DescribeInstances",
      "ec2:AttachVolume",
      "ecr:GetAuthorizationToken",
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:DescribeLogStreams",
      "logs:PutLogEvents",
      "cloudwatch:PutMetricData",
      # Snowflake workload identity signs this call.
      "sts:GetCallerIdentity",
    ]
    resources = ["*"]
  }

  statement {
    sid         = "DenyOutsideFrankfurt"
    effect      = "Deny"
    not_actions = ["sts:GetCallerIdentity"]
    resources   = ["*"]

    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }
}

resource "aws_iam_policy" "workload_boundary" {
  name        = "cdebite-workload-boundary"
  description = "Upper limit for every role CI creates for my workloads: read, add and decrypt only, Frankfurt only, no IAM"
  policy      = data.aws_iam_policy_document.workload_boundary.json
}
