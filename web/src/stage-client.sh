#!/usr/bin/env bash
# Build the receiver from the selected checkout into this worktree's dependency tree.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib/paths.sh"
cd "$SCENEWIRE/packages/render-stream-client"
# Stage the transport factory for closing the picture relay independently
# of the canvas, and the receiver's hash for profiles on plain HTTP pages.
exec "$REPO/scripts/heavy.sh" web-client -- "$SCENEWIRE/node_modules/.bin/tsdown" \
  src/index.ts src/transport.ts src/sha256.ts \
  --out-dir "$REPO/web/node_modules/@scenewire/render-stream-client"
