#!/usr/bin/env bash
# Hash of a plan's changes, so apply can prove it matches what I approved. Run in the
# stack folder: plan-fingerprint.sh <planfile>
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
