#!/usr/bin/env bash
# CDEBite check: CD publishes my pipeline image, and it runs anywhere without a build.
#   - the newest Image workflow run on main is green, and image-build is a required check
#   - that commit's image is in ECR and on Docker Hub with the same digest, as one image for
#     linux/amd64 and linux/arm64, with the commit baked in (CDEBITE_IMAGE_VERSION), a
#     provenance attestation and an SBOM; latest on Docker Hub points at it
#   - Docker Hub serves it to anyone, with no sign-in
#   - ECR keeps tags immutable, has a lifecycle policy and scanned the push
#   - a fresh clone with only a filled-in .env pulls the image (nothing built, no AWS
#     credentials) and starts Airflow healthy with the DAG loaded, next to anything already
#     running (its own Compose project, UI on port 8090), then removes itself
#
# Run from anywhere inside the repo:  bash scripts/check-image-publishing.sh
# Needs: aws sso login, gh signed in, Docker, jq, curl. About 5 to 10 minutes, most of it the
# first pull of the image (about 3 GB).
set -uo pipefail

ok()   { printf "  %-58s OK    %s\n" "$1" "${2:-}"; }
fail() { printf "  %-58s FAIL  %s\n" "$1" "${2:-}"; FAILED=1; }
info() { printf "  %-58s ..    %s\n" "$1" "${2:-}"; }
FAILED=0
REPO="Tbrown1998/cde_bite"
REGION="eu-central-1"
RULESET_ID=28897012
ECR_REPOSITORY="cdebite-airflow"
HUB_REPOSITORY="tbrown98/cde_bite"
CLEAN_PROJECT="cdebite-clean"
CLEAN_PORT=8090

cd "$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "Not inside a Git repo. cd ~/cde_bite first."; exit 1; }
if [[ -z "${AWS_PROFILE:-}" && -f .env ]]; then
  p=$(sed -n 's/^AWS_PROFILE=//p' .env | tail -1); [[ -n "$p" ]] && export AWS_PROFILE="$p"
fi

echo "== Tools and sign-ins"
acct=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
[[ -n "$acct" ]] && ok "AWS session" "${AWS_PROFILE:-default profile}" || { fail "AWS session" "run: aws sso login"; exit 1; }
gh auth status >/dev/null 2>&1 && ok "gh signed in" || { fail "gh signed in" "run: gh auth login"; exit 1; }
for t in docker jq curl; do
  command -v "$t" >/dev/null && ok "$t installed" || { fail "$t installed"; exit 1; }
done
docker version --format '{{.Server.Version}}' >/dev/null 2>&1 && ok "Docker engine reachable" \
  || { fail "Docker engine reachable" "start Docker Desktop and turn on WSL integration"; exit 1; }

echo "== GitHub"
run=$(gh api "repos/$REPO/actions/workflows/image.yml/runs?branch=main&per_page=20" \
  --jq '[.workflow_runs[] | select(.event == "push" or .event == "workflow_dispatch")][0]' 2>/dev/null)
if [[ -z "$run" || "$run" == "null" ]]; then
  fail "Image workflow has run on main" "no run yet: merge a change to the image, or run it by hand"; exit 1
fi
conclusion=$(jq -r '.conclusion' <<<"$run")
sha=$(jq -r '.head_sha' <<<"$run")
VERSION=${sha:0:12}
[[ "$conclusion" == "success" ]] && ok "newest Image run on main is green" "$VERSION, $(jq -r '.html_url' <<<"$run")" \
  || { fail "newest Image run on main is green" "${conclusion:-running}: $(jq -r '.html_url' <<<"$run")"; exit 1; }
jobs=$(gh api "repos/$REPO/actions/runs/$(jq -r .id <<<"$run")/jobs" --jq '[.jobs[] | "\(.name)=\(.conclusion)"] | sort | join(" ")' 2>/dev/null)
for j in "build (linux/amd64)" "build (linux/arm64)" "publish"; do
  [[ "$jobs" == *"$j=success"* ]] && ok "job $j" || fail "job $j" "$jobs"
done
app=$(gh api "repos/$REPO/rulesets/$RULESET_ID" \
  --jq '.rules[] | select(.type=="required_status_checks") | .parameters.required_status_checks[] | select(.context=="image-build") | .integration_id' 2>/dev/null)
[[ "$app" == "15368" ]] && ok "image-build is a required check" "from GitHub Actions only" \
  || fail "image-build is a required check" "${app:-missing}: terraform apply in infra/github"
secrets=$(gh api "repos/$REPO/actions/secrets" --jq '[.secrets[].name] | join(" ")' 2>/dev/null)
for s in AWS_IMAGE_ROLE_ARN DOCKERHUB_TOKEN; do
  [[ " $secrets " == *" $s "* ]] && ok "Actions secret $s" || fail "Actions secret $s" "missing"
done

echo "== Registries ($VERSION)"
ecr_digest=$(aws ecr describe-images --region "$REGION" --repository-name "$ECR_REPOSITORY" \
  --image-ids imageTag="$VERSION" --query 'imageDetails[0].imageDigest' --output text 2>/dev/null)
[[ "$ecr_digest" == sha256:* ]] && ok "ECR $ECR_REPOSITORY:$VERSION" "$ecr_digest" || fail "ECR $ECR_REPOSITORY:$VERSION" "not found"

# Docker Hub's registry API with an anonymous token: exactly what a stranger's docker pull does.
token=$(curl -fsS "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$HUB_REPOSITORY:pull" | jq -r .token)
accept="application/vnd.oci.image.index.v1+json,application/vnd.docker.distribution.manifest.list.v2+json"
hub_head() {
  curl -fsSI -H "Authorization: Bearer $token" -H "Accept: $accept" \
    "https://registry-1.docker.io/v2/$HUB_REPOSITORY/manifests/$1" 2>/dev/null \
    | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest" {print $2}'
}
hub_digest=$(hub_head "$VERSION")
latest_digest=$(hub_head latest)
[[ "$hub_digest" == sha256:* ]] && ok "Docker Hub $HUB_REPOSITORY:$VERSION, no sign-in" "$hub_digest" \
  || fail "Docker Hub $HUB_REPOSITORY:$VERSION, no sign-in" "not found or not public"
[[ -n "$ecr_digest" && "$ecr_digest" == "$hub_digest" ]] && ok "same digest in ECR and on Docker Hub" \
  || fail "same digest in ECR and on Docker Hub" "ECR ${ecr_digest:-?}, Hub ${hub_digest:-?}"
[[ "$latest_digest" == "$hub_digest" ]] && ok "latest is this commit" || fail "latest is this commit" "${latest_digest:-missing}"

index=$(curl -fsS -H "Authorization: Bearer $token" -H "Accept: $accept" \
  "https://registry-1.docker.io/v2/$HUB_REPOSITORY/manifests/$VERSION" 2>/dev/null)
platforms=$(jq -r '[.manifests[] | select(.platform.os != "unknown") | "\(.platform.os)/\(.platform.architecture)"] | sort | join(" ")' <<<"$index" 2>/dev/null)
[[ "$platforms" == "linux/amd64 linux/arm64" ]] && ok "one image for amd64 and arm64" "$platforms" \
  || fail "one image for amd64 and arm64" "${platforms:-none}"
n=$(jq '[.manifests[] | select(.annotations["vnd.docker.reference.type"] == "attestation-manifest")] | length' <<<"$index" 2>/dev/null)
[[ "${n:-0}" -ge 2 ]] && ok "attestations attached (provenance and SBOM)" "$n, one per platform" \
  || fail "attestations attached (provenance and SBOM)" "${n:-0}"
amd64_digest=$(jq -r '.manifests[] | select(.platform.architecture == "amd64" and .platform.os == "linux") | .digest' <<<"$index" 2>/dev/null)
att=$(jq -r --arg d "$amd64_digest" '.manifests[] | select(.annotations["vnd.docker.reference.digest"] == $d) | .digest' <<<"$index" 2>/dev/null)
if [[ -n "$att" ]]; then
  types=$(curl -fsS -H "Authorization: Bearer $token" -H "Accept: application/vnd.oci.image.manifest.v1+json" \
    "https://registry-1.docker.io/v2/$HUB_REPOSITORY/manifests/$att" 2>/dev/null \
    | jq -r '[.layers[].annotations["in-toto.io/predicate-type"]] | map(split("/") | .[-2] + "/" + .[-1]) | join(" ")')
  [[ "$types" == *provenance* && "$types" == *spdx* ]] && ok "amd64 has provenance and an SBOM" "$types" \
    || fail "amd64 has provenance and an SBOM" "${types:-none}"
fi

mut=$(aws ecr describe-repositories --region "$REGION" --repository-names "$ECR_REPOSITORY" \
  --query 'repositories[0].[imageTagMutability,imageScanningConfiguration.scanOnPush]' --output text 2>/dev/null)
[[ "$mut" == $'IMMUTABLE\tTrue' ]] && ok "ECR tags immutable, scan on push" || fail "ECR tags immutable, scan on push" "${mut:-unreadable}"
aws ecr get-lifecycle-policy --region "$REGION" --repository-name "$ECR_REPOSITORY" >/dev/null 2>&1 \
  && ok "ECR lifecycle policy (keeps the 20 newest)" || fail "ECR lifecycle policy (keeps the 20 newest)" "missing"
if [[ -n "$amd64_digest" ]]; then
  scan=$(aws ecr describe-image-scan-findings --region "$REGION" --repository-name "$ECR_REPOSITORY" \
    --image-id imageDigest="$amd64_digest" --query 'imageScanFindings.findingSeverityCounts' --output json 2>/dev/null)
  if [[ -n "$scan" && "$scan" != "null" ]]; then
    info "ECR scan of amd64 (base image and packages)" "$(jq -r 'to_entries | map("\(.key)=\(.value)") | join(" ")' <<<"$scan")"
  else
    info "ECR scan of amd64" "no findings, or the scan hasn't finished"
  fi
fi

echo "== A fresh machine: pull and run, nothing built, no credentials"
WORK=$(mktemp -d)
cleanup() {
  if [[ -d "$WORK/cde_bite" ]]; then
    (cd "$WORK/cde_bite" && COMPOSE_PROJECT_NAME=$CLEAN_PROJECT bash scripts/airflow-local.sh compose down --volumes >/dev/null 2>&1)
  fi
  rm -rf "$WORK"
}
trap cleanup EXIT
git clone --quiet --depth 1 "https://github.com/$REPO.git" "$WORK/cde_bite" 2>/dev/null \
  && ok "fresh clone of main" || { fail "fresh clone of main"; exit 1; }
docker image rm "$HUB_REPOSITORY:$VERSION" >/dev/null 2>&1 # so the pull is real
(
  cd "$WORK/cde_bite" || exit 1
  cp .env.example .env
  {
    echo "CDEBITE_IMAGE=$HUB_REPOSITORY:$VERSION"
    echo "CDEBITE_AWS_FROM_ENV=none"
    echo "AIRFLOW_UI_PORT=$CLEAN_PORT"
  } >> .env
  # No AWS sign-in reaches the containers: no profile, no exported keys.
  env -u AWS_PROFILE -u AWS_ACCESS_KEY_ID -u AWS_SECRET_ACCESS_KEY -u AWS_SESSION_TOKEN \
    COMPOSE_PROJECT_NAME=$CLEAN_PROJECT bash scripts/airflow-local.sh up > "$WORK/up.log" 2>&1
) && ok "airflow-local.sh up with only .env" "$HUB_REPOSITORY:$VERSION" \
  || { fail "airflow-local.sh up with only .env" "last lines:"; tail -15 "$WORK/up.log"; exit 1; }
grep -q "Pulling $HUB_REPOSITORY" "$WORK/up.log" && ! grep -qi "building\|=> \[" "$WORK/up.log" \
  && ok "pulled, nothing built" || fail "pulled, nothing built" "see the up log"
[[ ! -f "$WORK/cde_bite/.env.aws" ]] && ok "no AWS credentials handed to the containers" || fail "no AWS credentials handed to the containers" ".env.aws exists"

DC() { (cd "$WORK/cde_bite" && COMPOSE_PROJECT_NAME=$CLEAN_PROJECT bash scripts/airflow-local.sh compose "$@"); }
for s in postgres airflow-apiserver airflow-scheduler airflow-dag-processor airflow-triggerer; do
  h=$(DC ps --format json "$s" 2>/dev/null | jq -rs '.[0].Health // .[0].State')
  [[ "$h" == "healthy" ]] && ok "$s" "$h" || fail "$s" "${h:-not running}"
done
h=$(curl -fsS "http://localhost:$CLEAN_PORT/api/v2/monitor/health" 2>/dev/null | jq -r '.metadatabase.status + "/" + .scheduler.status')
[[ "$h" == "healthy/healthy" ]] && ok "UI on 127.0.0.1:$CLEAN_PORT (database/scheduler)" "$h" || fail "UI on 127.0.0.1:$CLEAN_PORT (database/scheduler)" "${h:-unreachable}"
v=$(DC exec -T airflow-scheduler bash -c 'echo $CDEBITE_IMAGE_VERSION' 2>/dev/null | tr -d '\r')
[[ "$v" == "$VERSION" ]] && ok "running image says it is $VERSION" || fail "running image says it is $VERSION" "${v:-none}"
dag=""
for _ in $(seq 1 18); do
  dag=$(DC exec -T airflow-scheduler airflow dags list -o json 2>/dev/null | jq -r '.[] | select(.dag_id == "cdebite_daily") | .dag_id')
  [[ -n "$dag" ]] && break
  sleep 5
done
[[ "$dag" == "cdebite_daily" ]] && ok "DAG cdebite_daily loaded" || fail "DAG cdebite_daily loaded" "not listed after 90 s"
e=$(DC exec -T airflow-scheduler airflow dags list-import-errors -o json 2>/dev/null | jq 'length' 2>/dev/null)
[[ "${e:-0}" == "0" ]] && ok "no DAG import errors" || fail "no DAG import errors" "$e"
info "cleanup" "the fresh copy, its containers and volumes are removed on exit"

echo
if [[ "$FAILED" == 0 ]]; then
  echo "ALL OK. Published: $HUB_REPOSITORY:$VERSION (and :latest), $ECR_REPOSITORY:$VERSION in ECR"
  exit 0
fi
echo "Some checks FAILED. Fix them and run this again."
exit 1
