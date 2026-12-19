# CI/CD: how a change reaches production

Every change, code or infrastructure, takes the same road: a feature branch, local checks, a
pull request with five required checks, a squash merge, then my approval before anything
touches AWS. Nobody, me included, can push to `main` directly.

<img src="diagrams/gif/commit_to_production.gif" alt="From commit to production" width="100%">

<sub>Source: [commit_to_production.mmd](diagrams/src/commit_to_production.mmd)</sub>

## Step by step

1. **Branch.** `git switch -c feature/<what_it_does>`. Pre-commit refuses commits on `main`.
2. **Commit.** Pre-commit runs on the changed files: file hygiene, gitleaks, ruff, the source
   registry rules, sqlfluff, shellcheck, terraform fmt and validate, tflint, actionlint,
   Checkov, hadolint, and the diagram check. A failure stops the commit and says why.
3. **Pull request.** GitHub Actions runs the five required checks:

   | Check | Workflow | What it proves |
   |---|---|---|
   | `quality-gates` | `quality.yml` | The same hooks pass on every file, the unit tests pass, Cosmos fits Airflow's constraints, the dbt project parses |
   | `secret-scan` | `quality.yml` | gitleaks finds no secret anywhere in the Git history |
   | `terraform-plan` | `terraform.yml` | Every AWS stack plans cleanly; each plan is posted on the PR as a comment |
   | `image-build` | `image.yml` | The image builds for amd64 and passes `.github/scripts/check-image.sh` (skipped in seconds if nothing the image uses changed) |
   | `dbt-pr-build` | `dbt.yml` | Changed dbt models and everything downstream build and pass their tests on real data in `CDEBITE_CI.PR_<number>_*` |

4. **Merge.** Squash only, once all five are green. The PR's dbt schemas are dropped
   (`dbt-pr-cleanup`) whether it merged or not.
5. **After the merge,** two things can happen, each only when its files changed:
   - **Terraform:** CI plans again. Stacks in `APPLY_STACKS` with changes wait in the
     `production` environment until I approve, then apply in order: account, network,
     storage, iam, snowflake, host. If the plan changed between approval and apply, the apply
     stops.
   - **Image:** CI builds amd64 and arm64 on native runners, checks each, then tags one
     multi-platform image in ECR and Docker Hub with the same digest.
6. **Every Monday 05:00 UTC** CI plans `main` and fails if AWS has drifted from the code.

## Releasing an image to production

<img src="diagrams/gif/image_release.gif" alt="From a merged change to the image in production" width="100%">

<sub>Source: [image_release.mmd](diagrams/src/image_release.mmd)</sub>

The image tag is the first 12 characters of the merge commit. A second small pull request
sets `image_tag` in `infra/aws/terraform.tfvars`; its apply writes a new launch template
version, and the next server that starts runs it (or `bash scripts/airflow-host.sh roll`
replaces the running one now). The plan fails if that tag isn't in ECR.

## How CI signs in

No AWS key and no Snowflake password is stored in GitHub. Each job asks GitHub for a signed
OIDC token and swaps it with AWS for a one-hour session on one role; Snowflake trusts that
session through workload identity. Which job gets which role:
[security.md](security.md#every-sign-in).

## Repo settings as code

`infra/github` holds the repository's settings: squash merge only, the `protect-main` ruleset
(no direct pushes, no force pushes, no deletion, the five required checks), the `production`
environment that only runs from `main` and waits for my approval, Dependabot alerts, and the
role ARNs as Actions secrets. Changing a setting in the GitHub UI shows up as drift.

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| Commit refused: "don't commit to branch" | I'm on `main` | `git branch --show-current` | `git switch -c feature/<name>` and commit there |
| `quality-gates` red | A hook or test failed | The job log names the hook | `uv run pre-commit run --all-files` locally, fix, push |
| `secret-scan` red | Something that looks like a secret was committed, even in an old commit | The gitleaks report in the log | Rotate the secret first, then rewrite the branch (never just delete the line) |
| `terraform-plan` red | Invalid Terraform, or the plan role can't read a new resource type | The stack's plan comment | Fix the code, or add the read permission in `infra/ci` from my laptop |
| `image-build` red | The image doesn't build or fails its checks | The `check-image.sh` output in the log | Run `bash scripts/airflow-local.sh up` locally to reproduce |
| `dbt-pr-build` red | A changed model or test fails on real data | The dbt log; failing rows in `CDEBITE_CI.PR_<n>_TEST_FAILURES` | Fix the model, push again |
| Apply job waiting forever | Waiting for my approval | Actions tab, "Review deployments" | Approve, or reject and fix |
| Apply: "plan changed since approval" | Someone (or a second merge) changed the plan | The fingerprint step in the log | Re-run the workflow on `main` and approve the new plan |
| Monday drift check red | Something was changed by hand in AWS | The plan output | Either put the change in code, or re-apply to undo it |

## Docs

- GitHub rulesets: https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets
- Environments and required reviewers: https://docs.github.com/en/actions/managing-workflow-runs-and-deployments/managing-deployments/managing-environments-for-deployment
- dbt slim CI with state and defer: https://docs.getdbt.com/best-practices/best-practice-workflows#run-only-modified-models-to-test-changes-slim-ci
- Docker multi-platform builds: https://docs.docker.com/build/building/multi-platform/
