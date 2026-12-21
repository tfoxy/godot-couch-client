#!/usr/bin/env bash
# Build the receiver from the selected checkout into this worktree's dependency tree.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib/paths.sh"
cd "$SCENEWIRE/packages/render-stream-client"
exec "$REPO/scripts/heavy.sh" web-client -- "$SCENEWIRE/node_modules/.bin/tsdown" \
  --out-dir "$REPO/web/node_modules/@scenewire/render-stream-client"
