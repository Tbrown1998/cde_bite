# Role Snowflake's storage integration assumes to read landing. The external ID is made
# here so the trust policy survives the integration being recreated.

resource "random_uuid" "snowflake_external_id" {}

data "aws_iam_policy_document" "snowflake_trust" {
  statement {
    sid     = "SnowflakeStorageIntegration"
    actions = ["sts:AssumeRole"]

    principals {
      type = "AWS"
      # Until the integration exists, trust only my own account.
      identifiers = [
        var.snowflake_iam_user_arn != "" ? var.snowflake_iam_user_arn : "arn:aws:iam::${local.account_id}:root"
      ]
    }

    condition {
      test     = "StringEquals"
      variable = "sts:ExternalId"
      values   = [random_uuid.snowflake_external_id.result]
    }
  }
}

resource "aws_iam_role" "snowflake" {
  name                 = "cdebite-snowflake-landing"
  path                 = var.workload_role_path
  description          = "Snowflake storage integration: list and read the landing bucket"
  assume_role_policy   = data.aws_iam_policy_document.snowflake_trust.json
  permissions_boundary = local.boundary_arn
  max_session_duration = 3600

  tags = {
    Component = "snowflake"
  }
}

data "aws_iam_policy_document" "snowflake" {
  statement {
    sid       = "ReadLandingFiles"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${local.storage.landing_bucket_arn}/*"]
  }

  statement {
    sid       = "ListLanding"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [local.storage.landing_bucket_arn]
  }

  statement {
    sid       = "DecryptLandingFiles"
    actions   = ["kms:Decrypt"]
    resources = [local.storage.data_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:aws:s3:arn"
      values   = [local.storage.landing_bucket_arn]
    }
  }
}

resource "aws_iam_role_policy" "snowflake" {
  name   = "read-landing"
  role   = aws_iam_role.snowflake.id
  policy = data.aws_iam_policy_document.snowflake.json
}
