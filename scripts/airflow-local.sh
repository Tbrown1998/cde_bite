#!/usr/bin/env bash
# Runs my Airflow stack (docker/compose.yaml) on this machine.
#
#   bash scripts/airflow-local.sh up            build (or pull) the image, start Airflow, wait until healthy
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
#
# Settings in .env that change what `up` does:
#   CDEBITE_IMAGE=tbrown98/cde_bite:latest   pull my published image instead of building it
#   CDEBITE_AWS_FROM_ENV=instance-role       on the EC2 host: the instance role signs requests
#   CDEBITE_AWS_FROM_ENV=none                no AWS credentials at all: Airflow starts and shows
#                                            the DAG, but tasks can't reach AWS or Snowflake
#   CDEBITE_COMPOSE_OVERRIDE=docker/compose.host.yaml
#                                            a second Compose file on top of docker/compose.yaml
#                                            (the EC2 host keeps its data on its own volume)
set -euo pipefail

# The repo root. On the EC2 host there is no Git checkout: the image carries docker/ and
# scripts/, unpacked next to each other, so the root is this script's parent folder.
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel 2>/dev/null || (cd "$(dirname "$0")/.." && pwd))
cd "$ROOT"
# Settings from .env, unless the same name is already set in this shell.
for name in AWS_PROFILE CDEBITE_IMAGE CDEBITE_AWS_FROM_ENV CDEBITE_COMPOSE_OVERRIDE AIRFLOW_UI_PORT; do
  if [[ -z "${!name:-}" && -f "$ROOT/.env" ]]; then
    value=$(sed -n "s/^${name}=//p" "$ROOT/.env" | tail -1 | tr -d '"')
    [[ -n "$value" ]] && export "$name=$value"
  fi
done
COMPOSE=(docker compose --env-file "$ROOT/.env" -f "$ROOT/docker/compose.yaml")
[[ -n "${CDEBITE_COMPOSE_OVERRIDE:-}" ]] && COMPOSE+=(-f "$ROOT/$CDEBITE_COMPOSE_OVERRIDE")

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
  case "${CDEBITE_AWS_FROM_ENV:-}" in
    instance-role) rm -f .env.aws; return ;;  # the EC2 instance role signs every request instead
    none) rm -f .env.aws; echo "No AWS credentials (CDEBITE_AWS_FROM_ENV=none): tasks can't reach AWS or Snowflake"; return ;;
  esac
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
    if [[ -n "${CDEBITE_IMAGE:-}" ]]; then
      echo "Pulling $CDEBITE_IMAGE (CDEBITE_IMAGE in .env); nothing is built"
      "${COMPOSE[@]}" pull --quiet
      "${COMPOSE[@]}" up --detach --no-build --wait
    else
      "${COMPOSE[@]}" up --detach --build --wait
    fi
    echo "Airflow is up: http://localhost:${AIRFLOW_UI_PORT:-8080} (user admin, password: bash scripts/airflow-local.sh password)"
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
