# The Airflow host's role. The host runs Airflow, its Postgres and the dlt extracts.

resource "aws_iam_role" "airflow_host" {
  name                 = "cdebite-airflow-host"
  path                 = var.workload_role_path
  description          = "Airflow host: pull its image, attach its Postgres volume, add dlt files to landing, write backups, read its secrets"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = local.boundary_arn
  max_session_duration = 3600

  tags = {
    Component = "airflow"
  }
}

resource "aws_iam_instance_profile" "airflow_host" {
  name = aws_iam_role.airflow_host.name
  path = var.workload_role_path
  role = aws_iam_role.airflow_host.name

  tags = {
    Component = "airflow"
  }
}

resource "aws_iam_role_policy" "session_manager" {
  name   = "session-manager"
  role   = aws_iam_role.airflow_host.id
  policy = data.aws_iam_policy_document.session_manager.json
}

data "aws_iam_policy_document" "airflow_host" {
  # checkov:skip=CKV_AWS_356:Describe calls and the ECR login token only accept "*"; attaching is limited by tags below

  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PullAirflowImage"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [local.storage.ecr_repository_arn]
  }

  statement {
    sid       = "FindDataVolume"
    actions   = ["ec2:DescribeVolumes", "ec2:DescribeInstances"]
    resources = ["*"]
  }

  # Both volume and instance must carry Component=airflow.
  statement {
    sid     = "AttachOwnDataVolume"
    actions = ["ec2:AttachVolume"]
    resources = [
      "${local.ec2_arn}:volume/*",
      "${local.ec2_arn}:instance/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Component"
      values   = ["airflow"]
    }
  }

  statement {
    sid = "UseDataKeyForVolume"
    actions = [
      "kms:DescribeKey",
      "kms:Decrypt",
      "kms:GenerateDataKeyWithoutPlaintext",
      "kms:ReEncryptFrom",
      "kms:ReEncryptTo",
    ]
    resources = [local.storage.data_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ec2.${var.region}.amazonaws.com"]
    }
  }

  statement {
    sid       = "VolumeGrant"
    actions   = ["kms:CreateGrant"]
    resources = [local.storage.data_key_arn]

    condition {
      test     = "Bool"
      variable = "kms:GrantIsForAWSResource"
      values   = ["true"]
    }
  }

  statement {
    sid       = "OwnOpsPrefix"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload"]
    resources = ["${local.storage.ops_bucket_arn}/airflow/*"]
  }

  statement {
    sid       = "ListOwnOpsPrefix"
    actions   = ["s3:ListBucket"]
    resources = [local.storage.ops_bucket_arn]

    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["airflow/*"]
    }
  }

  # SSM puts the parameter ARN in the encryption context, so KMS is limited to the same params.
  statement {
    sid       = "ReadOwnSecrets"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = local.secret_arns
  }

  statement {
    sid       = "DecryptOwnSecrets"
    actions   = ["kms:Decrypt"]
    resources = [local.storage.data_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }

    condition {
      test     = "StringLike"
      variable = "kms:EncryptionContext:PARAMETER_ARN"
      values   = local.secret_arns
    }
  }

  # With bucket keys on, the encryption context is the bucket ARN.
  statement {
    sid       = "EncryptOwnBucketObjects"
    actions   = ["kms:GenerateDataKey", "kms:Decrypt"]
    resources = [local.storage.data_key_arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.region}.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:aws:s3:arn"
      values   = [local.storage.landing_bucket_arn, local.storage.ops_bucket_arn]
    }
  }
}

resource "aws_iam_role_policy" "airflow_host" {
  name   = "airflow-host"
  role   = aws_iam_role.airflow_host.id
  policy = data.aws_iam_policy_document.airflow_host.json
}

# Landing is append-only: no s3:DeleteObject. dlt reads back its own load state.
# The bootcamp source bucket is in another account; dlt reads it with a key from SSM.
data "aws_iam_policy_document" "landing_writer" {
  statement {
    sid = "AddLandingFiles"
    actions = [
      "s3:PutObject",
      "s3:GetObject",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ]
    resources = ["${local.storage.landing_bucket_arn}/*"]
  }

  statement {
    sid = "ListLanding"
    actions = [
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
      "s3:GetBucketLocation",
    ]
    resources = [local.storage.landing_bucket_arn]
  }
}

resource "aws_iam_role_policy" "landing_writer" {
  name   = "landing-writer"
  role   = aws_iam_role.airflow_host.id
  policy = data.aws_iam_policy_document.landing_writer.json
}
