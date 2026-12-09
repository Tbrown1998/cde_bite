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
        "arn:aws:iam::${local.account_id}:oidc-provider/${local.oidc_host}",
      ],
    )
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
