# Bootstrap: the one bucket and KMS key that hold Terraform state for every other folder.
# Run once by hand from the laptop. Everything else uses this bucket as its backend (see ../backend.hcl).

data "aws_caller_identity" "current" {}

# Bucket names are global, so a random suffix keeps ours unique without
# putting the AWS account ID into a public repo.
resource "random_id" "suffix" {
  byte_length = 4
}

# ---- KMS key: state files can hold secrets, so they're encrypted with our own key ----

data "aws_iam_policy_document" "state_key" {
  # checkov:skip=CKV_AWS_109:Key policy, not an IAM policy: "*" means only this key, and the account root is the owner
  # checkov:skip=CKV_AWS_111:Same: the standard AWS key policy, access is then limited by IAM policies
  # checkov:skip=CKV_AWS_356:Same: a key policy's resource is always "*" (this key)
  # Standard key policy: the account owns the key, and IAM policies decide who can use it.
  # Step 5 gives the GitHub Actions roles kms:Decrypt/GenerateDataKey on this key through IAM.
  statement {
    sid       = "EnableIAMPolicies"
    actions   = ["kms:*"]
    resources = ["*"] # in a key policy, "*" means "this key"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]
    }
  }
}

resource "aws_kms_key" "state" {
  description             = "Encrypts Terraform state for cde_bite"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.state_key.json
}

resource "aws_kms_alias" "state" {
  name          = "alias/cdebite-tfstate"
  target_key_id = aws_kms_key.state.key_id
}

# ---- State bucket ----

resource "aws_s3_bucket" "state" {
  # checkov:skip=CKV_AWS_18:Access logging needs a second bucket; CloudTrail already records who touched state
  # checkov:skip=CKV_AWS_144:Cross-region replication would copy state out of Frankfurt; versioning covers recovery
  # checkov:skip=CKV2_AWS_62:No consumer for event notifications on state changes
  bucket = "cdebite-tfstate-${random_id.suffix.hex}"

  lifecycle {
    prevent_destroy = true # losing state means Terraform forgets everything it built
  }
}

resource "aws_s3_bucket_ownership_controls" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs off; only policies decide access
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled" # every apply keeps the previous state as an older version we can restore
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.state.arn
    }
    bucket_key_enabled = true # one data key per bucket instead of per object: far fewer KMS calls
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days           = var.noncurrent_version_days
      newer_noncurrent_versions = 10 # always keep the 10 most recent old versions
    }

    expiration {
      expired_object_delete_marker = true # tidies the delete markers left by .tflock files
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.state]
}

data "aws_iam_policy_document" "state_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }

  # Uploads that ask for no encryption get the bucket default (our key): that is how the
  # S3 backend writes. These two refuse uploads that explicitly ask for anything else.
  statement {
    sid       = "DenyNonKmsEncryptionHeader"
    effect    = "Deny"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Null"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["false"] # the header is present...
    }

    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption"
      values   = ["aws:kms"] # ...and asks for something other than KMS
    }
  }

  statement {
    sid       = "DenyOtherKmsKeys"
    effect    = "Deny"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Null"
      variable = "s3:x-amz-server-side-encryption-aws-kms-key-id"
      values   = ["false"]
    }

    condition {
      test     = "StringNotEquals"
      variable = "s3:x-amz-server-side-encryption-aws-kms-key-id"
      values   = [aws_kms_key.state.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.state]
}
