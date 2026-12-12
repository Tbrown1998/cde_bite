#!/usr/bin/env bash
# Runs my Airflow stack (docker/compose.yaml) on this machine.
#
#   bash scripts/airflow-local.sh up            build the image, start Airflow, wait until healthy
#   bash scripts/airflow-local.sh refresh-aws   new AWS credentials after `aws sso login`
#   bash scripts/airflow-local.sh password      the admin password for http://localhost:8080
#   bash scripts/airflow-local.sh airflow ...   any Airflow CLI command, e.g. dags list
#   bash scripts/airflow-local.sh logs [svc]    follow the logs (all services, or one)
#   bash scripts/airflow-local.sh down          stop everything, keep run history
#   bash scripts/airflow-local.sh reset         stop everything and delete run history
#
# Before Compose starts, it writes two git-ignored files in the repo root:
#   .env.airflow  Airflow's own secrets (Fernet key, JWT and API secrets, Postgres
#                 password), generated once and then kept, so sessions and history survive
#   .env.aws      AWS credentials exported from my SSO session. They expire with the
#                 session (4 hours), so after `aws sso login` run refresh-aws.
set -euo pipefail

ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cd "$ROOT"
COMPOSE=(docker compose --env-file "$ROOT/.env" -f "$ROOT/docker/compose.yaml")
# Use the AWS profile named in .env unless one is already set in this shell.
if [[ -z "${AWS_PROFILE:-}" && -f "$ROOT/.env" ]]; then
  profile=$(sed -n 's/^AWS_PROFILE=//p' "$ROOT/.env" | tail -1)
  [[ -n "$profile" ]] && export AWS_PROFILE="$profile"
fi

die() { echo "$*" >&2; exit 1; }

secret() { python3 -c 'import base64, os; print(base64.urlsafe_b64encode(os.urandom(32)).decode())'; }

write_airflow_env() {
  [[ -f .env.airflow ]] && return
  local pg
  pg=$(python3 -c 'import secrets; print(secrets.token_hex(24))')
  umask 077
  cat > .env.airflow <<EOF
# Airflow's own secrets for this machine, made by scripts/airflow-local.sh. Never commit.
AIRFLOW__CORE__FERNET_KEY=$(secret)
AIRFLOW__API_AUTH__JWT_SECRET=$(secret)
AIRFLOW__API__SECRET_KEY=$(secret)
POSTGRES_PASSWORD=${pg}
AIRFLOW__DATABASE__SQL_ALCHEMY_CONN=postgresql+psycopg://airflow:${pg}@postgres/airflow
EOF
  echo "Wrote .env.airflow (new Airflow secrets for this machine)"
}

write_aws_env() {
  if [[ "${CDEBITE_AWS_FROM_ENV:-}" == "instance-role" ]]; then
    rm -f .env.aws  # the EC2 instance role signs every request instead
    return
  fi
  aws sts get-caller-identity >/dev/null 2>&1 || die "No AWS session. Run: aws sso login"
  umask 077
  {
    echo "# Short-lived AWS credentials from my SSO session, made by scripts/airflow-local.sh."
    aws configure export-credentials --format env-no-export
  } > .env.aws.tmp
  mv .env.aws.tmp .env.aws
  echo "Wrote .env.aws (valid until $(sed -n 's/^AWS_CREDENTIAL_EXPIRATION=//p' .env.aws))"
}

[[ -f .env ]] || die "No .env in $ROOT. Run: cp .env.example .env, then fill it in."

case "${1:-help}" in
  up)
    write_airflow_env
    write_aws_env
    "${COMPOSE[@]}" up --detach --build --wait
    echo "Airflow is up: http://localhost:8080 (user admin, password: bash scripts/airflow-local.sh password)"
    ;;
  refresh-aws)
    write_aws_env
    # Compose recreates the containers whose environment changed. Running tasks restart.
    "${COMPOSE[@]}" up --detach --wait
    ;;
  password)
    "${COMPOSE[@]}" exec -T airflow-apiserver cat /opt/airflow/auth/passwords.json
    echo
    ;;
  airflow)
    shift
    "${COMPOSE[@]}" exec -T airflow-scheduler airflow "$@"
    ;;
  logs)
    shift
    "${COMPOSE[@]}" logs --follow --tail 100 "$@"
    ;;
  down)
    "${COMPOSE[@]}" down
    ;;
  reset)
    read -r -p "Delete Airflow's run history, logs and dlt's local folder? [y/N] " yes
    [[ "$yes" == "y" ]] && "${COMPOSE[@]}" down --volumes
    ;;
  compose)
    shift
    "${COMPOSE[@]}" "$@"
    ;;
  *)
    sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'
    ;;
esac
