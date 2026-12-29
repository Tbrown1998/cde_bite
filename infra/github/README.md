# infra/github

**In one sentence:** My GitHub repository's settings written as code: merge rules, the `protect-main` ruleset with its 5 required checks, the `production` environment that waits for my approval, and the secrets CI uses to find its AWS roles.

<p align="center"><img src="../../docs/diagrams/gif/commit_to_production.gif" alt="How a change goes from a commit to production" width="55%"></p>

How to read it:

- The purple boxes are what this folder sets up: the pull request rules, the 5 required checks and the approval gate before apply.
- Moving blue arrows: one change moving towards production.

## Why it's code

Settings clicked in the GitHub web page are easy to change by accident and impossible to review. Here, each one is a line I can read, and `terraform plan` here shows anything someone changed by hand. If the repo were lost, `terraform apply` would rebuild its settings. The weekly check in CI doesn't cover this folder, because planning it needs an admin token that CI never holds.

## Files

| File | What's in it |
|---|---|
| `backend.tf` | This root's state key, `github/terraform.tfstate` |
| `providers.tf` | Versions, and the GitHub provider. It has no token in it: it uses mine from the GitHub CLI |
| `main.tf` | The repo, its default branch, the ruleset, Dependabot alerts and the Docker Hub variable |
| `ci.tf` | The `production` environment and the four role secrets |
| `variables.tf`, `outputs.tf` | Four inputs, two outputs |

## Everything in state

11 resources:

| Address | Name on GitHub | What it sets |
|---|---|---|
| `github_repository.this` | `cde_bite` | Public. Squash merge only, with the PR title as the commit message. Merged branches are deleted. Secret scanning and push protection are on. `prevent_destroy`, so Terraform can never delete the repo |
| `github_branch_default.main` | `main` | The default branch |
| `github_repository_ruleset.protect_main` | `protect-main` | What has to be true before anything reaches `main` (below) |
| `github_repository_vulnerability_alerts.this` | Dependabot alerts | GitHub tells me when a library I use has a known hole |
| `github_actions_variable.dockerhub_username` | `DOCKERHUB_USERNAME` | The Docker Hub account CD pushes to. Not secret |
| `github_repository_environment.production` | `production` | Jobs that use it wait for my approval. Admins can't skip the wait |
| `github_repository_environment_deployment_policy.main_only` | `main` | Only `main` may use that environment |
| `github_actions_secret.plan_role_arn` | `AWS_PLAN_ROLE_ARN` | The AWS role a plan signs in as |
| `github_actions_secret.image_role_arn` | `AWS_IMAGE_ROLE_ARN` | The AWS role an image push signs in as |
| `github_actions_secret.dbt_role_arn` | `AWS_DBT_ROLE_ARN` | The AWS role a dbt pull request build signs in as |
| `github_actions_environment_secret.apply_role_arn` | `AWS_APPLY_ROLE_ARN` | The AWS role an apply signs in as. It belongs to `production`, so a job without my approval can't even read it |

A role ARN isn't a password: knowing it doesn't let anyone in. I keep the four as secrets so GitHub masks my AWS account ID in the logs.

## What the ruleset asks for

| Rule | Why |
|---|---|
| No deleting `main`, no force push | History can't be lost or rewritten |
| Linear history, squash only | One commit per pull request, easy to read and to undo |
| Changes only through a pull request, with every review thread resolved | Nothing arrives unread |
| 0 required approvals | GitHub doesn't let me approve my own pull request, and I work alone. The five checks and the apply approval stand in for it |
| 5 checks must pass: `quality-gates`, `secret-scan`, `terraform-plan`, `image-build`, `dbt-pr-build` | Each covers one part of the repo |
| Only the GitHub Actions app may report them | Another app can't post a fake green check |
| The branch must be up to date with `main` | The Terraform plan I read is the one that gets applied |
| Nobody can bypass it, me included | A rule with an exception for the owner of a one-person repo is no rule |

## Inputs and outputs

| Input | Default | What it sets |
|---|---|---|
| `github_owner` | `Tbrown1998` | The account that owns the repo |
| `repository_name` | `cde_bite` | The repo |
| `dockerhub_username` | `tbrown98` | The value of the Actions variable |
| `state_bucket` | The bucket in `../backend.hcl` | Where it reads `infra/ci`'s state, for the role ARNs |

| Output | Used for |
|---|---|
| `repo_url` | A quick check that it manages the right repo |
| `ruleset_id` | `gh api` calls about the ruleset |

## Running it

```bash
aws sso login                         # the state lives in S3
export GITHUB_TOKEN="$(gh auth token)"
cd infra/github
terraform init -backend-config=../backend.hcl
terraform plan
terraform apply
```

It runs from my laptop only, because it needs a GitHub token with admin rights on the repo, and CI should never hold one.

Not in here on purpose: the `DOCKERHUB_TOKEN` secret (its value would sit in state) and "who can create pull requests" (the provider doesn't support it yet).

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Reads | [infra/ci](../ci/README.md) | The CI role ARNs |
| Configures | [.github/workflows](../../.github/workflows/README.md) | Required check names, `production` environment, role secrets |
| Writes to | GitHub | Repo settings, ruleset, environment, secrets |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| A PR can't merge although checks are green | A check name changed in a workflow and no longer matches | The PR's checks list shows "Expected, waiting" | Make the job `name:` match, or update the ruleset here |
| A push to `main` was refused | On purpose | The push error names the `protect-main` ruleset | Use a branch and a PR |
| `401 Bad credentials` on plan | No `GITHUB_TOKEN` exported | `gh auth status` | `export GITHUB_TOKEN="$(gh auth token)"` |
| Apply jobs fail with `Not authorized` after rebuilding CI roles | The role ARN secrets are stale | Compare with `terraform output` in `infra/ci` | Re-apply this folder |
