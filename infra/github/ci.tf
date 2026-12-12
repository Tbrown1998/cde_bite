# What GitHub Actions needs to reach AWS: the production environment that gates
# every apply, and the role ARNs as secrets so the account ID stays out of logs.

# The role ARNs come from infra/ci's state, so that folder is applied first.
data "terraform_remote_state" "ci" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "ci/terraform.tfstate"
    region = "eu-central-1"
  }
}

data "github_user" "owner" {
  username = var.github_owner
}

# Any job that names this environment waits for my approval, and only runs from main.
resource "github_repository_environment" "production" {
  repository          = github_repository.this.name
  environment         = "production"
  prevent_self_review = false # I'm the only reviewer, so I approve my own runs
  can_admins_bypass   = false # not even the repo admin (me) can skip the approval

  reviewers {
    users = [tonumber(data.github_user.owner.id)]
  }

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }
}

resource "github_repository_environment_deployment_policy" "main_only" {
  repository     = github_repository.this.name
  environment    = github_repository_environment.production.environment
  branch_pattern = "main"
}

# ARNs aren't secret, but they contain the account ID, and Actions masks secrets in logs.
resource "github_actions_secret" "plan_role_arn" {
  repository  = github_repository.this.name
  secret_name = "AWS_PLAN_ROLE_ARN"
  value       = data.terraform_remote_state.ci.outputs.plan_role_arn
}

resource "github_actions_secret" "image_role_arn" {
  repository  = github_repository.this.name
  secret_name = "AWS_IMAGE_ROLE_ARN"
  value       = data.terraform_remote_state.ci.outputs.image_role_arn
}

resource "github_actions_secret" "dbt_role_arn" {
  repository  = github_repository.this.name
  secret_name = "AWS_DBT_ROLE_ARN"
  value       = data.terraform_remote_state.ci.outputs.dbt_role_arn
}

# Only jobs running in the production environment can even read this one.
resource "github_actions_environment_secret" "apply_role_arn" {
  repository  = github_repository.this.name
  environment = github_repository_environment.production.environment
  secret_name = "AWS_APPLY_ROLE_ARN"
  value       = data.terraform_remote_state.ci.outputs.apply_role_arn
}
