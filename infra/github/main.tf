# The cde_bite repo's settings as code. I first set them in the GitHub UI, then imported
# them here, so any change made outside Terraform shows up as drift and the repo can be rebuilt.
# Only the DOCKERHUB_TOKEN secret stays outside Terraform (its value would land in state).
# The CI environment and AWS role secrets are in ci.tf.

resource "github_repository" "this" {
  # checkov:skip=CKV_GIT_1:Public on purpose: reviewers read it, and rulesets are free only on public repos
  name        = var.repository_name
  description = "CDEBite food delivery data platform (CDE capstone)"
  visibility  = "public" # rulesets and environment approvals are free only on public repos

  has_issues      = true
  has_projects    = true
  has_wiki        = true
  has_discussions = false

  # Squash only: one PR = one commit on main, titled with the PR title.
  allow_squash_merge          = true
  allow_merge_commit          = false
  allow_rebase_merge          = false
  squash_merge_commit_title   = "PR_TITLE"
  squash_merge_commit_message = "BLANK"
  allow_auto_merge            = false
  # Merge commits are off, but GitHub still stores these two; pinned to what GitHub has so plan stays clean.
  merge_commit_title          = "PR_TITLE"
  merge_commit_message        = "PR_BODY"
  delete_branch_on_merge      = true # merged branches disappear from GitHub
  allow_update_branch         = true # "Always suggest updating pull request branches"
  web_commit_signoff_required = false

  # Free on public repos and already on by default: now written down, so turning them off shows as drift.
  security_and_analysis {
    secret_scanning {
      status = "enabled"
    }
    secret_scanning_push_protection {
      status = "enabled"
    }
  }

  lifecycle {
    prevent_destroy = true # `terraform destroy` here must never delete the repo
  }
}

resource "github_branch_default" "main" {
  repository = github_repository.this.name
  branch     = "main"
}

# Ruleset protect-main: nothing reaches main except a squash-merged PR. Applies to me too.
resource "github_repository_ruleset" "protect_main" {
  name        = "protect-main"
  repository  = github_repository.this.name
  target      = "branch"
  enforcement = "active"
  # No bypass_actors block: the bypass list is empty, so not even the repo owner can skip it.

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  rules {
    deletion                = true # "Restrict deletions"
    non_fast_forward        = true # "Block force pushes"
    required_linear_history = true

    pull_request {
      required_approving_review_count   = 0 # GitHub won't let me approve my own PR
      required_review_thread_resolution = true
      dismiss_stale_reviews_on_push     = false
      require_code_owner_review         = false
      require_last_push_approval        = false
      allowed_merge_methods             = ["squash"]
    }

    # The CI jobs that must pass before a PR can merge. integration_id 15368 is
    # the GitHub Actions app, so only Actions can report these checks, not another app
    # posting a status with the same name. Strict: the PR branch must be up to date
    # with main, so the Terraform plan I review is the one that gets applied.
    required_status_checks {
      strict_required_status_checks_policy = true

      required_check {
        context        = "quality-gates"
        integration_id = 15368
      }
      required_check {
        context        = "secret-scan"
        integration_id = 15368
      }
      required_check {
        context        = "terraform-plan"
        integration_id = 15368
      }
      required_check {
        context        = "image-build"
        integration_id = 15368
      }
      required_check {
        context        = "dbt-pr-build"
        integration_id = 15368
      }
    }
  }
}

# Dependabot alerts: GitHub tells me when a pinned dependency has a known vulnerability.
resource "github_repository_vulnerability_alerts" "this" {
  repository = github_repository.this.name
  enabled    = true
}

resource "github_actions_variable" "dockerhub_username" {
  repository    = github_repository.this.name
  variable_name = "DOCKERHUB_USERNAME"
  value         = var.dockerhub_username
}
