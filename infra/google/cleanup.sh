#!/usr/bin/env bash
# Deletes every Google Cloud project named "cde-bite" or whose ID starts with "cde-bite",
# Use it only for stray projects left by failed attempts. For the real project, run
# `terraform destroy` in this folder: its state lives in S3 since Step 4.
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

echo "Done. If you deleted the project Terraform manages, run 'terraform plan' here:"
echo "it will show the project as gone, and 'terraform apply' builds a fresh one."
