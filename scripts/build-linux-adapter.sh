#!/usr/bin/env bash
# Keep the receiver's C++ runtime requirements within Ubuntu 22.04's baseline.
set -euo pipefail
[[ $# = 0 ]] || { echo "usage: $0" >&2; exit 2; }
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
export CXX="$REPO/packaging/linux/cxx.sh" COUCHCLIENT_CXX_ROOT="$SCENEWIRE"
cd "$SCENEWIRE"
exec "$REPO/scripts/heavy.sh" linux-adapter -- "$RS/scripts/build-rs-core-ext.sh" --no-test
