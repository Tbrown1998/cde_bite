# VPC Flow Logs: one record per connection attempt in my VPC, accepted or rejected.
# They are my evidence that nothing reaches in and that traffic leaves only through
# the NAT gateway (or the S3 endpoint). Delivered to S3 as Parquet, partitioned by
# hour, so Athena can query them later. Cost: about 0.30 USD per GB delivered, and
# with two small hosts that is cents a month.

# The name gets a random suffix from AWS (bucket_prefix), which keeps the account
# ID out of the name and out of the public repo.
resource "aws_s3_bucket" "flow_logs" {
  # checkov:skip=CKV_AWS_18:This bucket is itself a log destination; logging it would log the logs
  # checkov:skip=CKV_AWS_144:Flow logs are diagnostic data, a copy in a second region isn't worth the cost
  # checkov:skip=CKV_AWS_145:Log delivery writes with SSE-S3; a KMS key would add 1 USD a month and a key policy for no real gain
  # checkov:skip=CKV2_AWS_62:Nothing needs to react to new log files
  bucket_prefix = "cdebite-flow-logs-"

  # Log files are disposable, so a destroy (only ever from my laptop) may empty it.
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "flow_logs" {
  bucket                  = aws_s3_bucket.flow_logs.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs off; I own every log file
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Versioning keeps an overwritten or deleted log file recoverable for a week.
resource "aws_s3_bucket_versioning" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id

  rule {
    id     = "expire-flow-logs"
    status = "Enabled"

    filter {}

    expiration {
      days = var.flow_log_retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 7
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  depends_on = [aws_s3_bucket_versioning.flow_logs]
}

locals {
  account_id      = data.aws_caller_identity.current.account_id
  log_source_arns = ["arn:aws:logs:${var.region}:${local.account_id}:*"]
}

# Only the log delivery service, acting for my own account, may write here. TLS only.
data "aws_iam_policy_document" "flow_logs" {
  statement {
    sid     = "AWSLogDeliveryWrite"
    actions = ["s3:PutObject"]
    resources = [
      "${aws_s3_bucket.flow_logs.arn}/vpc/AWSLogs/*",
      "${aws_s3_bucket.flow_logs.arn}/nat/AWSLogs/*",
    ]

    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = local.log_source_arns
    }
  }

  statement {
    sid       = "AWSLogDeliveryAclCheck"
    actions   = ["s3:GetBucketAcl"]
    resources = [aws_s3_bucket.flow_logs.arn]

    principals {
      type        = "Service"
      identifiers = ["delivery.logs.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = local.log_source_arns
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.flow_logs.arn, "${aws_s3_bucket.flow_logs.arn}/*"]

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
}

resource "aws_s3_bucket_policy" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id
  policy = data.aws_iam_policy_document.flow_logs.json

  depends_on = [aws_s3_bucket_public_access_block.flow_logs]
}

# Every network interface in the VPC, all traffic, aggregated every minute so new
# records show up quickly in a demo. Fields added to the default format: subnet and
# AZ, the instance, TCP flags, the original addresses behind NAT, the AWS service on
# the other end, the direction, and the path the traffic took
# (7 = through a gateway endpoint such as S3, 8 = through the internet gateway).
resource "aws_flow_log" "vpc" {
  vpc_id                   = aws_vpc.main.id
  traffic_type             = "ALL"
  log_destination_type     = "s3"
  log_destination          = "${aws_s3_bucket.flow_logs.arn}/vpc/"
  max_aggregation_interval = 60
  log_format = join(" ", [for f in [
    "version", "account-id", "interface-id", "srcaddr", "dstaddr",
    "srcport", "dstport", "protocol", "packets", "bytes",
    "start", "end", "action", "log-status",
    "vpc-id", "subnet-id", "az-id", "instance-id", "tcp-flags",
    "pkt-srcaddr", "pkt-dstaddr", "pkt-src-aws-service", "pkt-dst-aws-service",
    "flow-direction", "traffic-path",
  ] : "$${${f}}"])

  destination_options {
    file_format                = "parquet"
    hive_compatible_partitions = true
    per_hour_partition         = true
  }

  tags = {
    Name = "cdebite-vpc-flow-log"
  }

  depends_on = [aws_s3_bucket_policy.flow_logs]
}
