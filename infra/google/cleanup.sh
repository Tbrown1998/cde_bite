#!/usr/bin/env bash
# Deletes stray "cde-bite" projects from failed attempts. Use terraform destroy for the real one.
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

echo "Done. If the project Terraform manages was deleted, run 'terraform plan' here:"
echo "it will show the project as gone, and 'terraform apply' builds a fresh one."
