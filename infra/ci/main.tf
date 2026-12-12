# GitHub Actions signs in to AWS with short-lived OIDC tokens instead of stored keys.
# Each workflow job asks GitHub for a signed token, and AWS STS swaps it for a
# one-hour session on one of the roles below, if the token's claims match its trust policy.
#
# This folder is applied from my laptop only. CI can plan it (read only) but never
# apply it: a role that could edit its own permissions would have no real limit.

data "aws_caller_identity" "current" {}

data "aws_kms_alias" "state" {
  name = "alias/cdebite-tfstate"
}

locals {
  account_id    = data.aws_caller_identity.current.account_id
  state_key_arn = data.aws_kms_alias.state.target_key_arn
  bucket_arn    = "arn:aws:s3:::${var.state_bucket}"
  oidc_host     = "token.actions.githubusercontent.com"

  # The start of every "sub" claim from my repo. New repos get the immutable form
  # (names plus numeric IDs); older repos keep repo:owner/name.
  sub_prefix = (
    var.use_immutable_subject
    ? "repo:${var.github_owner}@${var.github_owner_id}/${var.repository_name}@${var.repository_id}"
    : "repo:${var.github_owner}/${var.repository_name}"
  )

  # Who may assume what. Exact matches only, no wildcards.
  plan_subjects = [
    "${local.sub_prefix}:pull_request",        # plans on pull requests from branches in my repo
    "${local.sub_prefix}:ref:refs/heads/main", # plans after merge and the weekly drift check
  ]
  apply_subjects = [
    "${local.sub_prefix}:environment:production", # only jobs that passed the production approval
  ]
  image_subjects = [
    "${local.sub_prefix}:ref:refs/heads/main", # images are pushed from main only
  ]
  dbt_subjects = [
    "${local.sub_prefix}:pull_request", # dbt builds a pull request's changes, then drops them
  ]

  ci_role_names = ["cdebite-github-plan", "cdebite-github-apply", "cdebite-github-image", var.dbt_role_name]
}

# AWS no longer checks thumbprints for GitHub's OIDC endpoint (it trusts the
# certificate authority instead), so no thumbprint_list is needed.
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

# Signs pull request dbt builds in to Snowflake, and nothing else. It has no AWS
# permissions at all: Snowflake's workload identity only needs a signed
# sts:GetCallerIdentity call, which AWS allows for every role. Snowflake maps this
# role's name to the CI_DBT user (infra/snowflake), whose role can build only in
# CDEBITE_CI and read bronze and production, never write them.
resource "aws_iam_role" "dbt" {
  name                 = var.dbt_role_name
  description          = "Pull request dbt builds: signs in to Snowflake as CI_DBT. No AWS permissions."
  assume_role_policy   = data.aws_iam_policy_document.trust["dbt"].json
  permissions_boundary = aws_iam_policy.ci_boundary.arn
  max_session_duration = var.max_session_seconds
}

# Read access for refreshing state. AWS's ReadOnlyAccess covers every service
# Terraform will ever need to read; the boundary removes the data reads from it.
resource "aws_iam_role_policy_attachment" "read_only" {
  for_each = {
    plan  = aws_iam_role.plan.name
    apply = aws_iam_role.apply.name
  }

  role       = each.value
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}
