#!/usr/bin/env bash
# Redraws my diagrams from their Mermaid sources (docs/diagrams/src/*.mmd) into
# docs/diagrams/png, svg and gif, inside a small Docker image, so nothing else needs
# installing. Only sources that changed since the last render are redrawn.
#
#   bash docs/diagrams/render/render-diagrams.sh               changed sources only
#   bash docs/diagrams/render/render-diagrams.sh --all         every diagram
#   bash docs/diagrams/render/render-diagrams.sh big_picture   just the named ones
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
image="cdebite-diagrams:local"

docker build --quiet --network host --tag "$image" "$repo_root/docs/diagrams/render" >/dev/null

docker run --rm \
  --user "$(id -u):$(id -g)" \
  --env HOME=/tmp \
  --volume "$repo_root/docs/diagrams:/diagrams" \
  "$image" /diagrams "$@"

python3 "$repo_root/docs/diagrams/render/check_diagrams.py"
