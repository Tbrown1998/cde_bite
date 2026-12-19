# One customer managed key for my data: landing files, backups, the Airflow host's
# EBS volume and the SSM secrets. With my own key, the key policy and IAM decide who
# can decrypt. The AWS managed keys (aws/s3, aws/ssm, aws/ebs) let any principal in
# the account decrypt through the service, so the only limit there is the service's
# own permissions.
#
# Each role gets kms:Decrypt only through one service and, where AWS supports it,
# only for one bucket or one set of parameters (encryption context conditions in infra/modules/iam).

data "aws_iam_policy_document" "data_key" {
  # checkov:skip=CKV_AWS_109:Key policy, not an IAM policy: "*" means only this key, and the account root is the owner
  # checkov:skip=CKV_AWS_111:Same: the standard AWS key policy, access is then limited by IAM policies
  # checkov:skip=CKV_AWS_356:Same: a key policy's resource is always "*" (this key)

  # Standard key policy: the account owns the key, and IAM policies decide who can use it.
  statement {
    sid       = "EnableIAMPolicies"
    actions   = ["kms:*"]
    resources = ["*"] # in a key policy, "*" means "this key"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  # Disabling or deleting this key makes every landing file, backup, volume and
  # secret unreadable. Only my admin role (or root) may do that, whatever any IAM policy says.
  statement {
    sid       = "OnlyAdminCanDisableOrDelete"
    effect    = "Deny"
    actions   = ["kms:ScheduleKeyDeletion", "kms:DisableKey", "kms:DisableKeyRotation"]
    resources = ["*"]

    principals {
      type        = "AWS"
      identifiers = ["*"]
    }

    condition {
      test     = "ArnNotLike"
      variable = "aws:PrincipalArn"
      values   = local.admin_principals
    }
  }
}

resource "aws_kms_key" "data" {
  description             = "Encrypts cde_bite data: landing files, backups, the host volume and SSM secrets"
  enable_key_rotation     = true
  rotation_period_in_days = 365
  deletion_window_in_days = 30
  policy                  = data.aws_iam_policy_document.data_key.json
}

resource "aws_kms_alias" "data" {
  name          = "alias/cdebite-data"
  target_key_id = aws_kms_key.data.key_id
}
