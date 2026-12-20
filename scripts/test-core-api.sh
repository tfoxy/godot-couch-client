#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
if [[ ! -f "$REPO/shell/core_ext/build/libcouch_core_ext.so" ]]; then
  "$REPO/scripts/build-core-ext.sh"
fi
mkdir -p "$REPO/.local"
scratch="$(mktemp -d "$REPO/.local/core-api.XXXXXX")"
echo "Core API logs: $scratch"
python3 "$REPO/tests/run_core_api.py" "$REPO" "$RS/receiver" "$scratch"
