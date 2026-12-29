# .github

This README lives in `workflows/` on purpose: GitHub shows a README in `.github/` on the repo's front page in place of the root one.

**In one sentence:** My GitHub Actions workflows and pull request template: the automatic checks every change must pass, and the jobs that ship a merged change to AWS, Snowflake, ECR and Docker Hub.

<p align="center"><img src="../../docs/diagrams/gif/commit_to_production.gif" alt="How a change goes from a commit to production" width="55%"></p>

How to read it:

- It follows the life of one change: my commit, the checks on my laptop, the pull request, the 5 required checks, the merge, then what runs after the merge.
- Purple boxes are GitHub. Nothing reaches `main` without all 5 checks green, and nothing reaches AWS without my approval.

The full story, with every rule and role, is in [docs/ci-cd.md](../../docs/ci-cd.md).

## What's here

| File | When it runs | Jobs | What it does |
|---|---|---|---|
| `workflows/quality.yml` | Every pull request, every push to `main` | `quality-gates`, `secret-scan` | Runs every pre-commit hook on every file, the Python tests and a `dbt parse`; scans the whole Git history for secrets with gitleaks |
| `workflows/terraform.yml` | Pull requests, pushes to `main`, Mondays 05:00 UTC, by hand | `plan (<stack>)`, `terraform-plan`, `apply` | Plans every stack and posts each plan on the PR. After a merge, if `aws` or `snowflake` has changes, the run waits for my approval in the `production` environment, then applies them. The Monday run fails if AWS has drifted from the code |
| `workflows/image.yml` | Pull requests, pushes to `main`, by hand | `image-build`, `image-build-arm64`, `publish` | If anything in the image changed, builds it for both processor types and checks it. On `main` it also publishes to ECR and Docker Hub. The tag is the commit's first 12 characters |
| `workflows/dbt.yml` | Pull requests (opened, pushed, closed) | `dbt-pr-build`, `dbt-pr-cleanup` | If `dbt/` changed, builds and tests all of it on real data in `CDEBITE_CI.PR_<number>_*`. Drops those schemas when the PR closes |
| `pull_request_template.md` | Every new PR | | What, why, and how I tested it |

## Each workflow, step by step

### `quality.yml`

1. Installs uv, Terraform, tflint and hadolint. hadolint and gitleaks are plain downloads, so their checksums are compared first.
2. Runs every pre-commit hook on every file, not only the changed ones (all but the one that blocks commits to `main`): formatting, linting for Python, SQL, shell, Terraform and Docker, and that every picture matches its source.
3. Runs the Python tests.
4. Parses the dbt project, which finds a broken reference without signing in to Snowflake.

`secret-scan` runs next to it and reads the whole Git history. A key that was committed and removed later is still a leaked key.

### `terraform.yml`

1. **Plan.** Four stacks at the same time, with a role that can only read. Each plan is a comment on the pull request, updated in place, with my account ID blanked out.
2. **Approve.** After the merge it plans again. If `aws` or `snowflake` has changes, the `apply` job waits in the `production` environment until I've read the plan and clicked. With no changes it's skipped.
3. **Apply.** `aws` first, then `snowflake`, because `snowflake` reads what `aws` made.

Merges wait for each other, so another merge can't slip in between the plan and the apply.

`bootstrap` and `ci` are planned but never applied here. They decide what CI may do, so CI doesn't get to change them.

### `image.yml`

One job runs twice at the same time, on an Intel machine and an ARM one, so neither has to imitate the other. My server is ARM, so I want both checked before I merge.

1. Looks at whether anything in the image changed. If not, it passes in seconds.
2. Builds the image and runs [`check-image.sh`](../scripts/check-image.sh) on it: not root, the pipeline and dbt start in their own Python, and the DAG loads with a task per table.
3. On `main` only: pushes it to ECR as `<commit>-amd64` or `<commit>-arm64`.

Then `publish` joins the two under one tag, `<commit>`, in Docker Hub and ECR. Docker picks the right one for the machine that pulls it.

If a build or a check fails, `publish` doesn't run, so nothing can run a half-finished release.

### `dbt.yml`

1. Looks at whether anything in `dbt/` changed. If not, it passes without signing in.
2. If it did, signs in and runs `dbt build` in the pull request's own schemas, on the real bronze.
3. When the pull request closes, drops those schemas.

## Settings they share

| Setting | Why |
|---|---|
| Every action is pinned to a commit, not a version tag | A tag can be moved to other code. A commit can't |
| `permissions: contents: read` at the top, more only where a job needs it | A job that only runs tests can't sign in to AWS |
| `concurrency` | A new push cancels the old checks of the same pull request. On `main`, applies and publishes wait their turn and are never cut off |
| `timeout-minutes` on every job | A stuck job ends by itself |
| `persist-credentials: false` | The GitHub token isn't left on disk for later steps |

## One change, all the way

I fix a typo in a staging model:

1. I push a branch and open a pull request. All four workflows start.
2. `quality.yml` lints the SQL. `terraform.yml` says "No changes" four times. `image.yml` builds, because the dbt project is inside the image. `dbt.yml` builds the whole dbt project in the pull request's own schemas.
3. All five checks are green, so I merge. The pull request's schemas are dropped.
4. `image.yml` publishes a new release. Production doesn't use it yet.
5. A second pull request sets `image_tag` to that release. Its plan shows a new launch template version. I merge, approve, and the next server runs it.

## The 5 required checks

The `protect-main` ruleset (in [infra/github](../../infra/github/README.md)) won't let a pull request merge until these are green:

| Check | From | Fails when |
|---|---|---|
| `quality-gates` | `quality.yml` | A hook, a test or `dbt parse` fails |
| `secret-scan` | `quality.yml` | gitleaks finds a key, token or password anywhere in history |
| `terraform-plan` | `terraform.yml` | Any stack fails to plan |
| `image-build` | `image.yml` | The image doesn't build or fails `.github/scripts/check-image.sh` |
| `dbt-pr-build` | `dbt.yml` | `dbt/` changed, and a model fails to build or fails a test |

## How CI signs in

No cloud keys are stored in GitHub. Each job asks GitHub for a short-lived OIDC token and trades it for an AWS role that trusts only this repository:

| Role | Used by | Can do |
|---|---|---|
| `cdebite-github-plan` | Every `plan` job | Read only. Can't read data, SSM parameters or secrets |
| `cdebite-github-apply` | `apply`, only in the `production` environment, only from `main` | Change the `aws` and `snowflake` stacks, inside the CI permissions boundary |
| `cdebite-github-image` | `image-build`, `image-build-arm64` and `publish`, only from `main` | Push to my ECR repository only |
| `cdebite-github-dbt` | `dbt-pr-build`, `dbt-pr-cleanup` | Sign in to Snowflake as `CI_DBT`, which can write only in `CDEBITE_CI` |

The role ARNs are Actions secrets written by `infra/github`; the roles themselves are in [infra/ci](../../infra/ci/README.md). The only stored token is `DOCKERHUB_TOKEN`.

## Connects to

| Direction | Folder or system | What passes |
|---|---|---|
| Runs | [.github/scripts](../scripts) | Image check, plan comments |
| Runs | `.pre-commit-config.yaml`, [tests/](../../tests/README.md), [dbt/](../../dbt/README.md) | The same checks I run locally |
| Applies | [infra/](../../infra/README.md) | `aws` and `snowflake` |
| Publishes | ECR `cdebite-airflow`, Docker Hub | The release image |
| Settings from | [infra/github](../../infra/github/README.md) | Ruleset, required checks, `production` environment, secrets |
| Roles from | [infra/ci](../../infra/ci/README.md) | The four CI roles |

## When it breaks

| Symptom | Likely cause | Confirm | Fix |
|---|---|---|---|
| `quality-gates` fails, my laptop passed | A hook I skipped locally, or a file pre-commit fixed in CI | The job log names the hook | `uv run pre-commit run --all-files`, commit the fixes |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` | The role doesn't trust this branch, event or environment | The failed job's log names the role and the token's `sub` | Fix the trust in `infra/ci` from my laptop |
| `terraform-plan` fails with `AccessDenied` | The plan role lacks a read for a new resource type | The plan log names the action | Add it to `infra/ci` policies, apply from my laptop |
| An apply waits forever | It needs my approval | The run page shows "Review deployments" | Approve it in GitHub |
| `dbt-pr-build` fails at sign-in | The dbt role or `CI_DBT` user changed | The job log shows the Snowflake sign-in error | Fix in `infra/ci` or `infra/snowflake` |
| `publish` fails | Docker Hub or its token | The job log | Re-run the failed job. ECR gets its tag last, so a release is never half there |
| Monday drift check fails | Someone changed AWS by hand | The plan shows the difference | Put the change in code, or apply to undo it |
