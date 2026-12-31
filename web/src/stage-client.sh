#!/usr/bin/env bash
# Build the receiver from the selected checkout into this worktree's dependency tree.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../../scripts/lib/paths.sh"
cd "$SCENEWIRE/packages/render-stream-client"
out="$REPO/web/node_modules/@scenewire/render-stream-client"
build=("$REPO/scripts/heavy.sh" web-client -- "$SCENEWIRE/node_modules/.bin/tsdown")
# Stage the transport factory for closing the picture relay independently
# of the canvas, and the receiver's hash for profiles on plain HTTP pages.
"${build[@]}" src/index.ts src/transport.ts src/sha256.ts --out-dir "$out"
# The separate audio build preserves the picture entries and adds the two
# standalone modules used off the page's main thread.
exec "${build[@]}" --config tsdown.audio.config.ts --out-dir "$out"
