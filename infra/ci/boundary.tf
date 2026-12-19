# Permissions boundary for every CI role: the most a CI role can ever do, whatever
# its own policies say. The roles' own policies grant the actual permissions; this
# boundary only takes things away, so a too-broad policy added later still can't
# reach past these lines.

data "aws_iam_policy_document" "ci_boundary" {
  # A boundary needs one broad Allow as its ceiling; the Deny statements below are the
  # real limits, and the roles' own policies decide what is actually granted.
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

  # Frankfurt only. Global services (IAM, STS, billing) have no region of their own.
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

  # ReadOnlyAccess also reads data. CI only needs configuration, so these are removed.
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
    # AWS's public parameters (for example the latest Amazon Linux AMI ID) stay readable.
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

  # CI can't change its own roles, this boundary or the OIDC provider. Only my laptop can.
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

  # Every role CI creates carries the workload boundary, and CI can't take it off.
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

  # CI builds the workload roles but never becomes one: a workload role can read
  # secrets and data, which this boundary keeps away from CI.
  statement {
    sid       = "NeverAssumeWorkloadRoles"
    effect    = "Deny"
    actions   = ["sts:AssumeRole"]
    resources = ["arn:aws:iam::${local.account_id}:role${var.workload_role_path}*"]
  }

  # No long-lived credentials, and no new OIDC trust, from CI.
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

  # The state store must survive any CI mistake: no deleting the bucket, its history,
  # its policy or its encryption, and no disabling or deleting its key.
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

  # Account settings (contacts, enabled regions, closing the account) are mine alone.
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

# ---- Workload boundary: the most any role CI creates can ever do ----
# The Airflow host role and Snowflake's landing role get their real
# permissions from infra/modules/iam. This ceiling makes sure that, whatever CI writes into
# those roles, they can never manage IAM, reach outside Frankfurt or delete history.

data "aws_iam_policy_document" "workload_boundary" {
  # checkov:skip=CKV_AWS_107:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_108:Boundary ceiling; the roles' own policies limit reads to named buckets and parameters
  # checkov:skip=CKV_AWS_109:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_111:Boundary ceiling, not a grant
  # checkov:skip=CKV_AWS_356:Boundary ceiling, not a grant
  statement {
    sid = "Ceiling"
    actions = [
      # S3: read, list and add files. No deletes, no bucket settings.
      "s3:GetObject",
      "s3:GetObjectVersion",
      "s3:GetBucketLocation",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:ListMultipartUploadParts",
      "s3:PutObject",
      "s3:AbortMultipartUpload",
      # KMS: use keys through services, never manage them.
      "kms:Decrypt",
      "kms:DescribeKey",
      "kms:GenerateDataKey",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:ReEncryptFrom",
      "kms:ReEncryptTo",
      "kms:CreateGrant",
      # SSM: read parameters and run the agent (Session Manager). No writes to parameters.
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
      # EC2: find and attach a data volume.
      "ec2:DescribeVolumes",
      "ec2:DescribeInstances",
      "ec2:AttachVolume",
      # ECR: pull images.
      "ecr:GetAuthorizationToken",
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      # Logs and metrics.
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:DescribeLogStreams",
      "logs:PutLogEvents",
      "cloudwatch:PutMetricData",
      # Identity check (Snowflake workload identity signs this call).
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
