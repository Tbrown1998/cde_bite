# My own key, not the AWS managed ones: those let any principal in the account decrypt
# through the service. Roles get kms:Decrypt per service and encryption context.

data "aws_iam_policy_document" "data_key" {
  # checkov:skip=CKV_AWS_109:Key policy, not an IAM policy: "*" means only this key, and the account root is the owner
  # checkov:skip=CKV_AWS_111:Same: the standard AWS key policy, access is then limited by IAM policies
  # checkov:skip=CKV_AWS_356:Same: a key policy's resource is always "*" (this key)

  statement {
    sid       = "EnableIAMPolicies"
    actions   = ["kms:*"]
    resources = ["*"] # in a key policy, "*" means "this key"

    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account_id}:root"]
    }
  }

  # Only my admin role (or root) may disable or delete the key.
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
