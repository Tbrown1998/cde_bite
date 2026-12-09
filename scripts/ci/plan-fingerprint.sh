#!/usr/bin/env bash
# Prints a SHA-256 fingerprint of the changes in a saved Terraform plan.
# Two plans with the same planned changes give the same fingerprint, so the apply
# job can prove it is applying exactly what I approved. Only the hash is printed:
# the plan JSON can contain secret values and never leaves the runner.
#
# Usage: plan-fingerprint.sh <planfile>   (run inside the stack's folder)
set -euo pipefail

planfile="${1:?usage: plan-fingerprint.sh <planfile>}"

terraform show -json "$planfile" \
  | jq -S '[.resource_changes[]?
            | select(.change.actions != ["no-op"])
            | {address, actions: .change.actions,
               before: .change.before, after: .change.after,
               after_unknown: .change.after_unknown}]' \
  | sha256sum \
  | cut -d' ' -f1
