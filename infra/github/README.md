# infra/github

**In one sentence:** My GitHub repository's settings written as code: merge rules, the `protect-main` ruleset with its 5 required checks, the `production` environment that waits for my approval, and the secrets CI uses to find its AWS roles.

<p align="center"><img src="../../docs/diagrams/gif/commit_to_production.gif" alt="How a change goes from a commit to production" width="100%"></p>

<sub>Still picture: [PNG](../../docs/diagrams/png/commit_to_production.png) · Source: [commit_to_production.mmd](../../docs/diagrams/src/commit_to_production.mmd) · [How to read my diagrams](../../docs/diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- The purple boxes are what this folder sets up: the pull request rules, the 5 required checks and the approval gate before apply.
- Moving blue arrows: one change moving towards production.

## Why it's code

Settings clicked in the GitHub web page are easy to change by accident and impossible to review. Here, each one is a line I can read, and the weekly drift check fails if someone changes one by hand. If the repo were lost, `terraform apply` would rebuild its settings.

## What's here

| File | What it sets |
|---|---|
| `main.tf` | The repo (public, squash merge only with the PR title, branches deleted after merge, secret scanning and push protection on, `prevent_destroy`), `main` as default branch, Dependabot alerts, the Docker Hub user name variable |
| `main.tf`, ruleset `protect-main` | On `main`: no deletion, no force push, linear history, changes only through a pull request with every review thread resolved, squash only, the branch up to date with `main`, and 5 checks that must pass: `quality-gates`, `secret-scan`, `terraform-plan`, `image-build`, `dbt-pr-build`. Only the GitHub Actions app may report them. Nobody can bypass it, me included |
| `ci.tf` | The `production` environment (deployments only from `main`, my approval needed), and the AWS role ARNs as Actions secrets: plan, image and dbt for the repo, apply only for `production` |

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
