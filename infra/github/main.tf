# Repo settings as code, imported from what I set in the UI. DOCKERHUB_TOKEN stays out
# (its value would land in state).

resource "github_repository" "this" {
  # checkov:skip=CKV_GIT_1:Public on purpose: reviewers read it, and rulesets are free only on public repos
  name        = var.repository_name
  description = "CDEBite food delivery data platform (CDE capstone)"
  visibility  = "public"

  has_issues      = true
  has_projects    = true
  has_wiki        = true
  has_discussions = false

  allow_squash_merge          = true
  allow_merge_commit          = false
  allow_rebase_merge          = false
  squash_merge_commit_title   = "PR_TITLE"
  squash_merge_commit_message = "BLANK"
  allow_auto_merge            = false
  # Merge commits are off, but GitHub still stores these; pinned so plan stays clean.
  merge_commit_title          = "PR_TITLE"
  merge_commit_message        = "PR_BODY"
  delete_branch_on_merge      = true
  allow_update_branch         = true
  web_commit_signoff_required = false

  security_and_analysis {
    secret_scanning {
      status = "enabled"
    }
    secret_scanning_push_protection {
      status = "enabled"
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}

resource "github_branch_default" "main" {
  repository = github_repository.this.name
  branch     = "main"
}

# Only squash-merged PRs reach main. No bypass actors, not even me.
resource "github_repository_ruleset" "protect_main" {
  name        = "protect-main"
  repository  = github_repository.this.name
  target      = "branch"
  enforcement = "active"

  conditions {
    ref_name {
      include = ["~DEFAULT_BRANCH"]
      exclude = []
    }
  }

  rules {
    deletion                = true
    non_fast_forward        = true
    required_linear_history = true

    pull_request {
      required_approving_review_count   = 0 # GitHub won't let me approve my own PR
      required_review_thread_resolution = true
      dismiss_stale_reviews_on_push     = false
      require_code_owner_review         = false
      require_last_push_approval        = false
      allowed_merge_methods             = ["squash"]
    }

    # 15368 is the GitHub Actions app, so no other app can fake these checks.
    # Strict, so the plan I review is the one that gets applied.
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

resource "github_repository_vulnerability_alerts" "this" {
  repository = github_repository.this.name
  enabled    = true
}

resource "github_actions_variable" "dockerhub_username" {
  repository    = github_repository.this.name
  variable_name = "DOCKERHUB_USERNAME"
  value         = var.dockerhub_username
}
