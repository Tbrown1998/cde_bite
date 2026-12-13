#!/usr/bin/env bash
# Runs my Airflow stack on the production EC2 host. systemd calls it (cdebite.service,
# cdebite-backup.timer); cloud-init installs it at first boot from the launch template.
#
#   cdebite-host install   Docker, the Compose plugin (checksum-verified), log rotation, swap
#   cdebite-host start     attach and mount the data volume, pull the release image, start Airflow
#   cdebite-host stop      back up Airflow's database to S3, stop Airflow, unmount the volume
#   cdebite-host backup    pg_dump of Airflow's database to the ops bucket
#   cdebite-host restore-test [s3-key]
#                          restores a backup (default: the newest) into a throwaway Postgres
#                          and compares it with the live database, to prove it restores
#   cdebite-host watch-spot
#                          waits for a Spot interruption notice, then stops Airflow cleanly
#   cdebite-host status    what is running, which image, where the data lives
#
# The host posts to my Slack alerts channel when it is up, when it stops, when a boot
# attempt fails and when AWS announces a Spot interruption.
#
# Settings come from /etc/cdebite/host.env, written by the launch template's user data.
# Everything that must survive the instance lives on the data volume (DATA_DIR):
#   postgres/              Airflow's metadata database (run history, task states)
#   airflow/.env.airflow   Airflow's own secrets (Fernet key, Postgres password), made once
#   airflow/auth/          the admin password file
#   airflow/logs/          task logs
# The instance itself is disposable: an Auto Scaling group of one on Spot can replace it at
# any time, and the next one picks up the same volume.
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
# systemd doesn't set HOME for system services; docker login and the AWS CLI keep files there.
export HOME=${HOME:-/root}

log() { echo "cdebite-host: $*"; }
die() { echo "cdebite-host: $*" >&2; exit 1; }

imds() {
  local token
  token=$(curl -fsS -X PUT http://169.254.169.254/latest/api/token -H "X-aws-ec2-metadata-token-ttl-seconds: 300")
  curl -fsS -H "X-aws-ec2-metadata-token: $token" "http://169.254.169.254/latest/meta-data/$1"
}

local_sh() { bash "$APP_DIR/scripts/airflow-local.sh" "$@"; }

# A short message to my Slack alerts channel, from the host itself (the same webhook the
# pipeline uses, read from SSM with the instance role). A notice is never worth failing
# for: every error here is logged and swallowed.
notify() {
  [[ "${SLACK_ALERTS:-off}" == "on" ]] || return 0
  local url body instance
  instance=$(imds instance-id 2>/dev/null || echo "unknown instance")
  url=$(aws ssm get-parameter --name "${SSM_PREFIX}/slack/alerts_webhook_url" --with-decryption \
    --query Parameter.Value --output text 2>/dev/null) || { log "Slack notice not sent (no webhook)"; return 0; }
  [[ "$url" == https://hooks.slack.com/* ]] || { log "Slack notice not sent (not a Slack webhook)"; return 0; }
  body=$(python3 -c 'import json, sys; print(json.dumps({"text": sys.argv[1]}))' ":desktop_computer: Airflow host $instance: $1") || return 0
  if curl -fsS --max-time 10 -o /dev/null -H 'Content-Type: application/json' --data "$body" "$url"; then
    log "Slack notice sent: $1"
  else
    log "Slack notice not sent (webhook call failed)"
  fi
  return 0
}

# ---- install --------------------------------------------------------------------------

install_host() {
  if ! command -v docker >/dev/null; then
    log "installing Docker"
    dnf install -y -q docker
  fi

  # Docker's own log files: rotate them so a chatty container can't fill the disk.
  mkdir -p /etc/docker
  if [[ ! -f /etc/docker/daemon.json ]]; then
    cat > /etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "20m", "max-file": "3" }
}
EOF
  fi

  # Amazon Linux ships Docker without the Compose plugin. I pin the release and check its
  # SHA-256 before installing, so a changed download never runs.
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

# A little swap, so a memory spike slows a task down instead of killing it. Nice to have,
# never a reason to stop the boot. The file is built under a temporary name and only
# moved into place once it is a valid swap area, so a cut-off attempt can't leave a broken
# /swapfile behind. dd rather than fallocate: XFS (the root file system here) can refuse
# swap on preallocated extents. Amazon Linux 2023's mkswap has no --quiet flag.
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

# ---- the data volume ------------------------------------------------------------------

# The volume can still be attached to the instance this one replaced: AWS detaches it when
# that instance finishes terminating. So I wait for it to become available, then attach.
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

  # On Nitro instances the volume shows up as an NVMe device whose serial is the volume ID.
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
  # A brand-new volume has no file system yet. blkid finds one on every later boot, so an
  # existing volume is never formatted again.
  if ! blkid "$DEVICE" >/dev/null 2>&1; then
    log "formatting the new volume $VOLUME_ID (first boot ever)"
    mkfs.xfs -q -L cdebite-data "$DEVICE"
  fi
  mkdir -p "$DATA_DIR"
  mount -o noatime "$DEVICE" "$DATA_DIR"
  log "mounted $VOLUME_ID at $DATA_DIR"

  mkdir -p "$DATA_DIR/postgres" "$DATA_DIR/airflow/auth" "$DATA_DIR/airflow/logs"
  chmod 700 "$DATA_DIR/airflow"
  # The Airflow containers run as uid 50000 and write their own files here.
  chown "$AIRFLOW_UID:0" "$DATA_DIR/airflow/auth" "$DATA_DIR/airflow/logs"
  chmod 770 "$DATA_DIR/airflow/auth" "$DATA_DIR/airflow/logs"
}

# ---- the release ----------------------------------------------------------------------

# The image is the release: it carries the Compose files and the helper script, so the host
# always runs the Compose setup that was built and checked with that image.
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

  # Airflow's secrets must match the database on the volume, so they live there too.
  ln -sfn "$DATA_DIR/airflow/.env.airflow" "$APP_DIR/.env.airflow"

  umask 077
  cat > "$APP_DIR/.env" <<EOF
# Written by cdebite-host from /etc/cdebite/host.env. No secrets: the instance role signs
# every AWS and Snowflake request, and source credentials are read from SSM at run time.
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

# Any failed step ends the script (set -e); this tells Slack that a boot attempt failed.
# systemd tries again after 30 s, up to 5 times in 2 hours.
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
  notify "up and running ${IMAGE##*:} with the data volume $VOLUME_ID ($(imds instance-type 2>/dev/null), $(imds placement/availability-zone 2>/dev/null))"
}

# ---- stop and back up -----------------------------------------------------------------

backup() {
  if ! docker ps --format '{{.Names}}' | grep -q '^cdebite-postgres-1$'; then
    log "Postgres isn't running; nothing to back up"
    return 0
  fi
  local key
  key="airflow/pg_dump/$(date -u +%Y/%m/%d)/airflow-$(date -u +%Y%m%dT%H%M%SZ)-$(imds instance-id).dump"
  # Custom format: compressed, and pg_restore can restore one table at a time. Checked
  # explicitly: stop() calls this after ||, where set -e doesn't apply.
  if ! docker exec cdebite-postgres-1 pg_dump --username airflow --dbname airflow --format custom \
    | aws s3 cp - "s3://${OPS_BUCKET}/${key}" --only-show-errors; then
    log "backup to s3://${OPS_BUCKET}/${key} failed"
    return 1
  fi
  log "backed up Airflow's database to s3://${OPS_BUCKET}/${key}"
}

stop() {
  local saved="backed up to S3"
  backup || { saved="BACKUP FAILED (the data volume still has everything)"; log "backup failed; the data volume still has everything"; }
  notify "stopping (shutdown, Spot interruption or a new release): Airflow database $saved"
  [[ -f "$APP_DIR/scripts/airflow-local.sh" ]] && local_sh down || true
  if mountpoint -q "$DATA_DIR"; then
    sync
    umount "$DATA_DIR" || log "couldn't unmount $DATA_DIR; it detaches with the instance"
  fi
}

# Proves a backup can be restored, without touching the live database: loads the dump into
# a throwaway Postgres container (same image as the live one) and compares row counts of
# the tables that hold the run history. The live database keeps running throughout.
restore_test() {
  local key=${1:-} image live restored table ok=0
  # Globals, not locals: the EXIT trap below runs after this function has returned.
  RESTORE_SCRATCH=cdebite-restore-test
  RESTORE_TMP=$(mktemp -d)
  if [[ -z "$key" ]]; then
    key=$(aws s3api list-objects-v2 --bucket "$OPS_BUCKET" --prefix airflow/pg_dump/ \
      --query 'sort_by(Contents, &LastModified)[-1].Key' --output text)
  fi
  [[ -n "$key" && "$key" != "None" ]] || die "no backup in s3://$OPS_BUCKET/airflow/pg_dump/"
  image=$(docker inspect --format '{{.Config.Image}}' cdebite-postgres-1 2>/dev/null) || die "the live Postgres isn't running"
  # EXIT, not RETURN: die() exits the script, and the throwaway container must go either way.
  trap 'docker rm -f "$RESTORE_SCRATCH" >/dev/null 2>&1; rm -rf "$RESTORE_TMP"' EXIT
  aws s3 cp "s3://${OPS_BUCKET}/${key}" "$RESTORE_TMP/airflow.dump" --only-show-errors
  log "restoring s3://${OPS_BUCKET}/${key} ($(stat -c %s "$RESTORE_TMP/airflow.dump") bytes) into a throwaway Postgres"

  docker rm -f "$RESTORE_SCRATCH" >/dev/null 2>&1 || true
  docker run -d --name "$RESTORE_SCRATCH" --network none -e POSTGRES_USER=airflow -e POSTGRES_DB=airflow \
    -e POSTGRES_HOST_AUTH_METHOD=trust "$image" >/dev/null
  # Over TCP: the image's first-start setup runs a temporary server on the socket only, so
  # TCP answers once the real server is up.
  for _ in $(seq 1 30); do
    docker exec "$RESTORE_SCRATCH" pg_isready -h 127.0.0.1 -U airflow -d airflow -q 2>/dev/null && break
    sleep 2
  done
  docker exec -i "$RESTORE_SCRATCH" pg_restore --username airflow --dbname airflow --no-owner --exit-on-error < "$RESTORE_TMP/airflow.dump"

  printf '%-20s %12s %12s\n' table live restored
  # Airflow 3.4 splits XComs over two tables (xcom_v1, xcom_v2), so I compare the tables
  # every run always writes to.
  for table in dag_run task_instance log; do
    live=$(docker exec cdebite-postgres-1 psql -U airflow -d airflow -Atc "select count(*) from $table")
    restored=$(docker exec "$RESTORE_SCRATCH" psql -U airflow -d airflow -Atc "select count(*) from $table")
    printf '%-20s %12s %12s\n' "$table" "$live" "$restored"
    # Runs only ever get added, so a backup can be behind the live database but never ahead.
    [[ "$restored" =~ ^[0-9]+$ && "$restored" -gt 0 && "$restored" -le "$live" ]] || ok=1
  done
  docker exec "$RESTORE_SCRATCH" psql -U airflow -d airflow -Atc \
    "select 'newest run in the backup: ' || run_id || ' at ' || start_date from dag_run order by start_date desc nulls last limit 1"
  if [[ $ok == 0 ]]; then
    log "restore test passed: $key"
  else
    die "restore test FAILED: $key"
  fi
}

# Spot gives two minutes' notice before it takes an instance back. This polls for that
# notice and stops the stack cleanly at once (backup, Compose down, unmount), instead of
# hoping the shutdown at the end of the two minutes leaves enough time.
watch_spot() {
  local action
  log "watching for a Spot interruption notice"
  while true; do
    if action=$(imds spot/instance-action 2>/dev/null) && [[ -n "$action" ]]; then
      log "Spot interruption notice: $action"
      notify "Spot interruption notice ($action): stopping Airflow cleanly before AWS takes the instance back"
      systemctl stop cdebite.service || true
      # Nothing left to do: wait for the instance to go.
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
  restore-test) restore_test "${2:-}" ;;
  watch-spot) watch_spot ;;
  status)  status ;;
  *)       sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
