# GitHub Actions OIDC roles. Applied from my laptop only: a role that could edit its own
# permissions would have no real limit.

data "aws_caller_identity" "current" {}

data "aws_kms_alias" "state" {
  name = "alias/cdebite-tfstate"
}

locals {
  account_id    = data.aws_caller_identity.current.account_id
  state_key_arn = data.aws_kms_alias.state.target_key_arn
  bucket_arn    = "arn:aws:s3:::${var.state_bucket}"
  oidc_host     = "token.actions.githubusercontent.com"

  # New repos get the immutable sub form (names plus numeric IDs).
  sub_prefix = (
    var.use_immutable_subject
    ? "repo:${var.github_owner}@${var.github_owner_id}/${var.repository_name}@${var.repository_id}"
    : "repo:${var.github_owner}/${var.repository_name}"
  )

  plan_subjects = [
    "${local.sub_prefix}:pull_request",
    "${local.sub_prefix}:ref:refs/heads/main",
  ]
  apply_subjects = [
    "${local.sub_prefix}:environment:production",
  ]
  image_subjects = [
    "${local.sub_prefix}:ref:refs/heads/main",
  ]
  dbt_subjects = [
    "${local.sub_prefix}:pull_request",
  ]

  ci_role_names = ["cdebite-github-plan", "cdebite-github-apply", "cdebite-github-image", var.dbt_role_name]
}

# AWS no longer checks thumbprints for GitHub's OIDC endpoint.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_policy_document" "trust" {
  for_each = {
    plan  = local.plan_subjects
    apply = local.apply_subjects
    image = local.image_subjects
    dbt   = local.dbt_subjects
  }

  statement {
    sid     = "GitHubActionsOidc"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = each.value
    }
  }
}

resource "aws_iam_role" "plan" {
  name                 = "cdebite-github-plan"
  description          = "CI terraform plan: reads AWS config and Terraform state, changes nothing"
  assume_role_policy   = data.aws_iam_policy_document.trust["plan"].json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = var.max_session_seconds
}

resource "aws_iam_role" "apply" {
  name                 = "cdebite-github-apply"
  description          = "CI terraform apply on main, after my approval in the production environment"
  assume_role_policy   = data.aws_iam_policy_document.trust["apply"].json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = var.max_session_seconds
}

resource "aws_iam_role" "image" {
  name                 = "cdebite-github-image"
  description          = "CD image push from main to my ECR repository"
  assume_role_policy   = data.aws_iam_policy_document.trust["image"].json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = var.max_session_seconds
}

# Signs PR dbt builds in to Snowflake (CI_DBT user). No AWS permissions: workload identity
# only needs sts:GetCallerIdentity, which every role can call.
resource "aws_iam_role" "dbt" {
  name                 = var.dbt_role_name
  description          = "Pull request dbt builds: signs in to Snowflake as CI_DBT. No AWS permissions."
  assume_role_policy   = data.aws_iam_policy_document.trust["dbt"].json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = var.max_session_seconds
}

resource "aws_iam_role_policy_attachment" "read_only" {
  for_each = {
    plan  = aws_iam_role.plan.name
    apply = aws_iam_role.apply.name
  }

  role       = each.value
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}
