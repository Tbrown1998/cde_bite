#!/usr/bin/env bash
# Runs Airflow on the EC2 host. systemd calls it; cloud-init installs it at first boot.
#
#   cdebite-host install              Docker, Compose plugin, log rotation, swap
#   cdebite-host start                attach the data volume, pull the image, start Airflow
#   cdebite-host stop                 back up the Airflow DB to S3, stop, unmount
#   cdebite-host backup               pg_dump of the Airflow DB to the ops bucket
#   cdebite-host watch-spot           stop cleanly on a Spot interruption notice
#   cdebite-host status
#
# Anything that must outlive the instance lives on the data volume (DATA_DIR).
set -euo pipefail

ENV_FILE=/etc/cdebite/host.env
# shellcheck source=/dev/null
[[ -f "$ENV_FILE" ]] && source "$ENV_FILE"

: "${AWS_REGION:?}" "${VOLUME_NAME:?}" "${IMAGE:?}" "${REGISTRY:?}" "${OPS_BUCKET:?}"
DATA_DIR=${DATA_DIR:-/data}
APP_DIR=${APP_DIR:-/opt/cdebite}
DEVICE_NAME=${DEVICE_NAME:-/dev/sdf}
AIRFLOW_UID=50000
export AWS_REGION AWS_DEFAULT_REGION=$AWS_REGION
# systemd doesn't set HOME for system services.
export HOME=${HOME:-/root}

log() { echo "cdebite-host: $*"; }
die() { echo "cdebite-host: $*" >&2; exit 1; }

imds() {
  local token
  token=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
  curl -fsS -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$1"
}

local_sh() { bash "$APP_DIR/scripts/airflow-local.sh" "$@"; }

# Tells Slack about a failure. If Slack itself fails, it's only logged.
notify() {
  local url body
  url=$(aws ssm get-parameter --name "${SSM_PREFIX}/slack/alerts_webhook_url" --with-decryption \
    --query Parameter.Value --output text) \
    && body=$(python3 -c 'import json, sys; print(json.dumps({"text": sys.argv[1]}))' ":desktop_computer: Airflow host: $1") \
    && curl -fsS --max-time 10 -o /dev/null -H 'Content-Type: application/json' --data "$body" "$url" \
    || log "couldn't tell Slack: $1"
}

install_host() {
  if ! command -v docker >/dev/null; then
    log "installing Docker"
    dnf install -y -q docker
  fi

  mkdir -p /etc/docker
  if [[ ! -f /etc/docker/daemon.json ]]; then
    cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "3" }
}
EOF
  fi

  # Amazon Linux has no Compose plugin. Pinned and checksum-verified.
  local plugin=/usr/local/lib/docker/cli-plugins/docker-compose
  if [[ ! -x "$plugin" ]] || ! "$plugin" version --short 2>/dev/null | grep -qx "${COMPOSE_VERSION#v}"; then
    log "installing Docker Compose $COMPOSE_VERSION"
    local arch tmp
    arch=$(uname -m)
    tmp=$(mktemp)
    curl -fsSL --retry 5 -o "$tmp" \
      "https://github.com/docker/compose/releases/download/${COMPOSE_VERSION}/docker-compose-linux-${arch}"
    echo "${COMPOSE_SHA256}  ${tmp}" | sha256sum --check --status || { rm -f "$tmp"; die "Compose download failed its checksum"; }
    install -D -m 0755 "$tmp" "$plugin"
    rm -f "$tmp"
  fi

  add_swap || log "no swap this boot; Airflow runs without it"

  systemctl enable --now docker
}

# Swap is nice to have, never a reason to fail boot. Built under a temp name so a cut-off
# run can't leave a broken /swapfile. dd, not fallocate: XFS refuses preallocated swap.
add_swap() {
  swapon --show=NAME --noheadings | grep -qx /swapfile && return 0
  if [[ -f /swapfile ]] && swapon /swapfile 2>/dev/null; then
    return 0
  fi
  log "adding ${SWAP_GB:-4} GiB swap"
  rm -f /swapfile /swapfile.new
  dd if=/dev/zero of=/swapfile.new bs=1M count=$(( ${SWAP_GB:-4} * 1024 )) status=none || return 1
  chmod 600 /swapfile.new
  mkswap /swapfile.new >/dev/null || return 1
  mv /swapfile.new /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo "/swapfile none swap defaults 0 0" >> /etc/fstab
  swapon /swapfile
}

# The volume may still be attached to the instance this one replaced, so wait for it.
attach_volume() {
  local instance_id az vol state attached_to i
  instance_id=$(imds instance-id)
  az=$(imds placement/availability-zone)

  for i in $(seq 1 90); do
    read -r vol state attached_to < <(aws ec2 describe-volumes \
      --filters "Name=tag:Name,Values=${VOLUME_NAME}" "Name=availability-zone,Values=${az}" \
      --query 'Volumes[0].[VolumeId, State, Attachments[0].InstanceId]' --output text)
    [[ -n "$vol" && "$vol" != "None" ]] || die "no volume named $VOLUME_NAME in $az"

    if [[ "$attached_to" == "$instance_id" ]]; then
      break
    elif [[ "$state" == "available" ]]; then
      log "attaching $vol"
      aws ec2 attach-volume --volume-id "$vol" --instance-id "$instance_id" --device "$DEVICE_NAME" >/dev/null
      aws ec2 wait volume-in-use --volume-ids "$vol"
      break
    fi
    (( i % 6 == 1 )) && log "$vol is $state (attached to ${attached_to}); waiting for it to free up"
    sleep 10
  done
  [[ "$attached_to" == "$instance_id" || "$state" == "available" ]] || die "$vol never became available"

  # On Nitro the volume is an NVMe device whose serial is the volume ID.
  VOLUME_ID=$vol
  DEVICE="/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${vol//-/}"
  for i in $(seq 1 60); do
    [[ -e "$DEVICE" ]] && return
    sleep 2
  done
  die "$vol is attached but $DEVICE never appeared"
}

mount_volume() {
  if mountpoint -q "$DATA_DIR"; then
    return
  fi
  # Only format a brand-new volume.
  if ! blkid "$DEVICE" >/dev/null 2>&1; then
    log "formatting the new volume $VOLUME_ID (first boot ever)"
    mkfs.xfs -q -L cdebite-data "$DEVICE"
  fi
  mkdir -p "$DATA_DIR"
  mount -o noatime "$DEVICE" "$DATA_DIR"
  log "mounted $VOLUME_ID at $DATA_DIR"

  mkdir -p "$DATA_DIR/postgres" "$DATA_DIR/airflow/auth" "$DATA_DIR/airflow/logs"
  chmod 700 "$DATA_DIR/airflow"
  chown "$AIRFLOW_UID:0" "$DATA_DIR/airflow/auth" "$DATA_DIR/airflow/logs"
  chmod 770 "$DATA_DIR/airflow/auth" "$DATA_DIR/airflow/logs"
}

# The image carries the Compose files, so the host always runs what was built with it.
unpack_release() {
  log "pulling $IMAGE"
  aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRY" >/dev/null
  docker pull --quiet "$IMAGE" >/dev/null

  local cid staging
  staging=$(mktemp -d)
  cid=$(docker create "$IMAGE")
  docker cp "$cid:/opt/cde_bite/docker" "$staging/docker"
  docker cp "$cid:/opt/cde_bite/scripts" "$staging/scripts"
  docker rm "$cid" >/dev/null
  [[ -f "$staging/docker/compose.yaml" && -f "$staging/docker/compose.host.yaml" && -f "$staging/scripts/airflow-local.sh" ]] \
    || die "$IMAGE has no Compose files for the host; publish a newer image"

  rm -rf "$APP_DIR"
  mkdir -p "$APP_DIR"
  mv "$staging/docker" "$staging/scripts" "$APP_DIR/"
  rmdir "$staging"

  # Airflow's secrets must match the database on the volume.
  ln -sfn "$DATA_DIR/airflow/.env.airflow" "$APP_DIR/.env.airflow"

  umask 077
  cat > "$APP_DIR/.env" <<EOF
# Written by cdebite-host. No secrets here: the instance role signs every request.
CDEBITE_IMAGE=${IMAGE}
CDEBITE_AWS_FROM_ENV=instance-role
CDEBITE_COMPOSE_OVERRIDE=docker/compose.host.yaml
CDEBITE_DATA_DIR=${DATA_DIR}
CDEBITE_DAGS_PAUSED_AT_CREATION=false
AWS_REGION=${AWS_REGION}
SSM_PREFIX=${SSM_PREFIX}
LANDING_BUCKET_URL=${LANDING_BUCKET_URL}
SNOWFLAKE_ACCOUNT=${SNOWFLAKE_ACCOUNT}
SNOWFLAKE_USER=${SNOWFLAKE_USER}
SNOWFLAKE_WAREHOUSE=${SNOWFLAKE_WAREHOUSE}
DBT_TARGET=prod
CDEBITE_SLACK_ALERTS=${SLACK_ALERTS}
EOF
}

on_start_exit() {
  local rc=$?
  [[ $rc == 0 ]] || notify "boot attempt failed (exit $rc). Log: bash scripts/airflow-host.sh boot-log"
}

start() {
  trap on_start_exit EXIT
  attach_volume
  mount_volume
  unpack_release
  log "starting Airflow"
  local_sh up
  log "ready: $IMAGE, data on $VOLUME_ID"
}

backup() {
  if ! docker ps --format '{{.Names}}' | grep -q '^cdebite-postgres-1$'; then
    log "Postgres isn't running; nothing to back up"
    return 0
  fi
  local key
  key="airflow/pg_dump/$(date -u +%Y/%m/%d)/airflow-$(date -u +%Y%m%dT%H%M%SZ)-$(imds instance-id).dump"
  # Checked explicitly: stop() calls this after ||, where set -e doesn't apply.
  if ! docker exec cdebite-postgres-1 pg_dump --username airflow --dbname airflow --format custom \
    | aws s3 cp - "s3://${OPS_BUCKET}/${key}" --only-show-errors; then
    log "backup to s3://${OPS_BUCKET}/${key} failed"
    return 1
  fi
  log "backed up Airflow's database to s3://${OPS_BUCKET}/${key}"
}

stop() {
  backup || notify "backup failed while stopping. The data volume still has everything"
  [[ -f "$APP_DIR/scripts/airflow-local.sh" ]] && local_sh down || true
  if mountpoint -q "$DATA_DIR"; then
    sync
    umount "$DATA_DIR" || log "couldn't unmount $DATA_DIR; it detaches with the instance"
  fi
}

# Spot gives two minutes' notice; stop cleanly as soon as it arrives.
watch_spot() {
  local action
  log "watching for a Spot interruption notice"
  while true; do
    if action=$(imds spot/instance-action 2>/dev/null) && [[ -n "$action" ]]; then
      log "Spot interruption notice: $action"
      systemctl stop cdebite.service || true
      sleep infinity
    fi
    sleep 5
  done
}

status() {
  echo "image:   $IMAGE"
  echo "volume:  $(findmnt --noheadings --output SOURCE,TARGET,SIZE,USED "$DATA_DIR" 2>/dev/null || echo "not mounted")"
  echo "boot:    $(systemctl is-active cdebite.service 2>/dev/null)"
  if [[ -f "$APP_DIR/scripts/airflow-local.sh" ]]; then
    local_sh compose ps --format 'table {{.Service}}\t{{.Status}}'
  else
    echo "release: not unpacked yet (bash scripts/airflow-host.sh boot-log)"
  fi
}

case "${1:-}" in
  install) install_host ;;
  start)   start ;;
  stop)    stop ;;
  backup)  backup ;;
  watch-spot) watch_spot ;;
  status)  status ;;
  *)       sed -n '4,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
