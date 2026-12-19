#!/usr/bin/env bash
# Reaches my production Airflow host from my laptop. The host has no public IP, no inbound
# rule and no SSH key: every command here goes through AWS Systems Manager, which the SSM
# agent on the host dials out to.
#
#   bash scripts/airflow-host.sh status          the group, the instance, the release, the services
#   bash scripts/airflow-host.sh tunnel [port]   Airflow UI on http://localhost:<port> (default 8080)
#   bash scripts/airflow-host.sh password        the admin password for the UI
#   bash scripts/airflow-host.sh airflow ...     any Airflow CLI command, e.g. dags list-runs cdebite_daily
#   bash scripts/airflow-host.sh logs [service]  the last 100 lines of the Compose logs
#   bash scripts/airflow-host.sh boot-log        the boot service's journal (attach, pull, start)
#   bash scripts/airflow-host.sh backup          a pg_dump of Airflow's database to S3, now
#   bash scripts/airflow-host.sh restore-test [key]
#                                                restore the newest backup (or that S3 key) into a
#                                                throwaway Postgres on the host and compare it
#   bash scripts/airflow-host.sh roll            replace the instance with one on the current
#                                                launch template (a new release, a new AMI)
#   bash scripts/airflow-host.sh shell           an interactive shell on the host
#   bash scripts/airflow-host.sh run '<cmd>'     any shell command on the host, as root
#
# Needs: aws sso login as my admin role. tunnel and shell also need the Session Manager
# plugin for the AWS CLI (session-manager-plugin).
set -euo pipefail

REGION=${AWS_REGION:-eu-central-1}
GROUP=cdebite-airflow-host
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
if [[ -z "${AWS_PROFILE:-}" && -f "$ROOT/.env" ]]; then
  p=$(sed -n 's/^AWS_PROFILE=//p' "$ROOT/.env" | tail -1 | tr -d '"'); [[ -n "$p" ]] && export AWS_PROFILE="$p"
fi
export AWS_REGION=$REGION AWS_DEFAULT_REGION=$REGION

die() { echo "$*" >&2; exit 1; }

instance_id() {
  local id
  id=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$GROUP" \
    --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId | [0]' --output text 2>/dev/null) || true
  [[ -n "$id" && "$id" != "None" ]] || die "No running host. Is infra/runtime.json on and image_tag set in infra/aws/terraform.tfvars?"
  echo "$id"
}

# Runs a shell command on the host as root through SSM Run Command and prints its output.
# Returns the command's own exit code.
on_host() {
  local id cmd_id status params i
  id=$(instance_id)
  params=$(jq -cn --arg c "$1" '{commands: [$c], executionTimeout: ["3600"]}')
  cmd_id=$(aws ssm send-command --instance-ids "$id" --document-name AWS-RunShellScript \
    --comment "airflow-host.sh" --parameters "$params" --query Command.CommandId --output text)
  for ((i = 0; i < ${ON_HOST_TIMEOUT:-600}; i += 2)); do
    sleep 2
    status=$(aws ssm get-command-invocation --command-id "$cmd_id" --instance-id "$id" \
      --query Status --output text 2>/dev/null) || continue
    case "$status" in
      Pending | InProgress | Delayed) continue ;;
      *) break ;;
    esac
  done
  aws ssm get-command-invocation --command-id "$cmd_id" --instance-id "$id" \
    --query StandardOutputContent --output text
  if [[ "$status" != "Success" ]]; then
    aws ssm get-command-invocation --command-id "$cmd_id" --instance-id "$id" \
      --query StandardErrorContent --output text >&2 || true
    echo "($status on $id)" >&2
    return 1
  fi
}

host_airflow() {
  local args
  printf -v args '%q ' "$@"
  on_host "bash /opt/cdebite/scripts/airflow-local.sh airflow $args"
}

status() {
  aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$GROUP" \
    --query 'AutoScalingGroups[0].{desired: DesiredCapacity, min: MinSize, max: MaxSize, instances: Instances[].[InstanceId, LifecycleState, HealthStatus, InstanceType, AvailabilityZone]}' \
    --output yaml
  local id
  id=$(instance_id)
  aws ec2 describe-instances --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].{lifecycle: InstanceLifecycle, private_ip: PrivateIpAddress, public_ip: PublicIpAddress, launched: LaunchTime}' \
    --output yaml
  echo "ssm_agent: $(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$id" \
    --query 'InstanceInformationList[0].PingStatus' --output text)"
  on_host "/usr/local/sbin/cdebite-host status"
}

case "${1:-help}" in
  status) status ;;
  tunnel)
    port=${2:-8080}
    command -v session-manager-plugin >/dev/null || die "Install the Session Manager plugin first (see infra/modules/host/README.md)."
    echo "Airflow UI on http://localhost:$port (Ctrl+C closes the tunnel). Password: bash scripts/airflow-host.sh password"
    aws ssm start-session --target "$(instance_id)" --document-name AWS-StartPortForwardingSession \
      --parameters "{\"portNumber\":[\"8080\"],\"localPortNumber\":[\"$port\"]}"
    ;;
  password) on_host "cat /data/airflow/auth/passwords.json; echo" ;;
  airflow) shift; host_airflow "$@" ;;
  logs)
    shift
    printf -v svc '%q ' "$@"
    on_host "bash /opt/cdebite/scripts/airflow-local.sh compose logs --no-color --tail 100 $svc"
    ;;
  boot-log) on_host "journalctl -u cdebite.service --no-pager -n 100 -o cat" ;;
  backup) on_host "systemctl start cdebite-backup.service && journalctl -u cdebite-backup.service --no-pager -n 3 -o cat" ;;
  restore-test)
    printf -v key '%q' "${2:-}"
    on_host "/usr/local/sbin/cdebite-host restore-test $key 2>&1"
    ;;
  shell)
    command -v session-manager-plugin >/dev/null || die "Install the Session Manager plugin first (see infra/modules/host/README.md)."
    aws ssm start-session --target "$(instance_id)"
    ;;
  roll)
    # The old instance stops first (backup, Compose down, volume detaches), then the new one
    # boots and attaches the same volume: two can't run at once, only one can hold it.
    instance_id >/dev/null
    rid=$(aws autoscaling start-instance-refresh --auto-scaling-group-name "$GROUP" --strategy Rolling \
      --preferences '{"MinHealthyPercentage": 0, "MaxHealthyPercentage": 100, "SkipMatching": true, "InstanceWarmup": 300}' \
      --query InstanceRefreshId --output text)
    echo "Instance refresh $rid started; this takes about 5 to 10 minutes."
    for ((i = 0; i < 120; i++)); do
      sleep 15
      st=$(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$GROUP" --instance-refresh-ids "$rid" \
        --query 'InstanceRefreshes[0].[Status, PercentageComplete, StatusReason]' --output text)
      echo "  $st"
      case "$st" in Successful* | Failed* | Cancelled* | RollbackSuccessful* | RollbackFailed*) break ;; esac
    done
    [[ "$st" == Successful* ]] || die "The refresh didn't succeed: $st"
    echo "New instance $(instance_id) is in service. Airflow takes a few more minutes: bash scripts/airflow-host.sh status"
    ;;
  run) shift; on_host "$*" ;;
  *) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//' ;;
esac
