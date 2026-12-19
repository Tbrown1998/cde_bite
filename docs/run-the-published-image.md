# Running my published image

Every merge to `main` that changes the pipeline publishes a new image, built and checked by
GitHub Actions ([`.github/workflows/image.yml`](../.github/workflows/image.yml)). Nothing needs
to be built locally to run it.

| Registry | Image | Who pulls it |
|---|---|---|
| Docker Hub (public) | [`tbrown98/cde_bite`](https://hub.docker.com/r/tbrown98/cde_bite) `:latest` or `:<commit>` | Anyone, no sign-in |
| Amazon ECR (private) | `cdebite-airflow:<commit>` | My Airflow EC2 host ([infra/modules/host](../infra/modules/host/README.md)); the layers come through my S3 gateway endpoint |

`<commit>` is the first 12 characters of the Git commit the image was built from. Both
registries serve the same digest, for `linux/amd64` and `linux/arm64` (Apple Silicon runs it
natively). The tag is also inside the image as `CDEBITE_IMAGE_VERSION`, and every pipeline run
records it in `AUDIT.PIPELINE_RUNS`, so each run traces back to the exact code it ran.

## Start it on any machine

<p align="center"><img src="diagrams/png/where_it_runs.png" alt="The same image runs on my laptop, on the production host, and on any other machine" width="100%"></p>

<sub>Still picture: [PNG](diagrams/png/where_it_runs.png) · Source: [where_it_runs.mmd](diagrams/src/where_it_runs.mmd) · [How to read my diagrams](diagrams/README.md#how-to-read-my-diagrams)</sub>

How to read it:

- One image, three places: my laptop, the production server, and anyone's machine pulling it from Docker Hub.
- The image never changes; only where its AWS access comes from does: my SSO session on the laptop, the instance role on the server, and nothing at all on a grader's machine (Airflow and the DAG still start).

Needs Docker with Compose v2, Git, Bash and Python 3 (the helper script uses it to generate
Airflow's secrets), nothing else. About 3 GB to download the first time.

```bash
git clone https://github.com/Tbrown1998/cde_bite.git
cd cde_bite
cp .env.example .env
echo 'CDEBITE_IMAGE=tbrown98/cde_bite:latest' >> .env
echo 'CDEBITE_AWS_FROM_ENV=none' >> .env
bash scripts/airflow-local.sh up
```

`up` pulls the image instead of building it, generates Airflow's own secrets for this machine
(`.env.airflow`, git-ignored), starts Postgres and the four Airflow services, and waits until all
of them are healthy. Then:

- open http://localhost:8080, user `admin`, password from `bash scripts/airflow-local.sh password`
- the `cdebite_daily` DAG shows every task: extract, branch and load per source table, the
  freshness check, a task per dbt model and test, and the run audit
- `bash scripts/airflow-local.sh down` stops it, `bash scripts/airflow-local.sh reset` also
  deletes its run history

A specific build instead of the newest: `CDEBITE_IMAGE=tbrown98/cde_bite:<commit>`.

## What runs without my credentials, and what doesn't

The image holds no secrets. With `CDEBITE_AWS_FROM_ENV=none`, Airflow, the scheduler and the DAG
all work, but a triggered run fails at its first task: every task signs in to AWS (SSM for source
credentials, S3 for landing) and to Snowflake (workload identity on an AWS role), and only my
account's roles are allowed in. That's on purpose: no password, key or token for my sources
exists anywhere a pulled image could reach.

To run the pipeline end to end, leave `CDEBITE_AWS_FROM_ENV` empty and sign in to AWS first
(`aws sso login`); `up` then exports the session into `.env.aws` for the containers. That works
for an AWS identity my Snowflake account trusts, which today means my own admin role.

## How it gets published

```text
pull request ──> image-build (amd64 build + .github/scripts/check-image.sh, nothing pushed)
merge to main ─> version ──> build amd64 ─┐  push by digest, check  ┌─> publish: tag <commit>
                             build arm64 ─┘  (native runners)       │   in ECR and Docker Hub,
                                                                    └─  latest on Docker Hub,
                                                                        same digest proved
```

- AWS sign-in is a short-lived OIDC session on `cdebite-github-image`, which can push to one ECR
  repository and is trusted only for runs on `main`.
- Docker Hub sign-in is an access token (read and write, with an expiry) in the
  `DOCKERHUB_TOKEN` secret. Docker Hub only offers OIDC sign-in to paid organisations.
- Each platform is pushed by digest only, with no tag, then pulled back and checked. `latest`
  only moves after both platforms pass.
- Each image carries a provenance attestation (how and from which commit it was built) and an
  SBOM (every package inside). ECR scans every push for known vulnerabilities.
- ECR tags are immutable: a tag always means the same image. ECR keeps the 20 newest images.
