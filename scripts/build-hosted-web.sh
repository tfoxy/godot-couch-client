#!/usr/bin/env bash
# Build the page a session host serves at its own root, without touching the dedicated site.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
export COUCHCLIENT_SCENEWIRE_ROOT="$SCENEWIRE"
# The receiver builder reads its artifacts from its crate's local target directory.
unset CARGO_TARGET_DIR
exec "$REPO/scripts/heavy.sh" hosted-web -- python3 "$REPO/scripts/build-hosted-web.py" "$@"
