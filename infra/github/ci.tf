# Production environment and role ARN secrets. infra/ci is applied first.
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

# Jobs in this environment wait for my approval and only run from main.
resource "github_repository_environment" "production" {
  repository          = github_repository.this.name
  environment         = "production"
  prevent_self_review = false # I'm the only reviewer
  can_admins_bypass   = false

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

# Not secret, but secrets keep the account ID masked in logs.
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

resource "github_actions_environment_secret" "apply_role_arn" {
  repository  = github_repository.this.name
  environment = github_repository_environment.production.environment
  secret_name = "AWS_APPLY_ROLE_ARN"
  value       = data.terraform_remote_state.ci.outputs.apply_role_arn
}
