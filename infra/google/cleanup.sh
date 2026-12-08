#!/usr/bin/env bash
# Deletes every Google Cloud project named "cde-bite" or whose ID starts with "cde-bite",
# then removes this folder's local Terraform state so the next apply starts clean.
# Deleted projects stay recoverable for 30 days (gcloud projects undelete <id>).
set -euo pipefail
cd "$(dirname "$0")"

mapfile -t IDS < <(gcloud projects list \
  --filter='name=cde-bite OR projectId~^cde-bite' \
  --format='value(projectId)')

if [[ ${#IDS[@]} -eq 0 ]]; then
  echo "No cde-bite projects found. Nothing to delete."
else
  echo "These projects will be deleted:"
  printf '  %s\n' "${IDS[@]}"
  read -rp "Type DELETE to confirm: " ANSWER
  [[ "$ANSWER" == "DELETE" ]] || { echo "Cancelled."; exit 1; }
  for id in "${IDS[@]}"; do
    gcloud projects delete "$id" --quiet
  done
fi

rm -rf terraform.tfstate terraform.tfstate.backup google.tfplan
echo "Done. Local state cleared."
