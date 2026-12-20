#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
bash "$REPO/scripts/lib/ensure-core.sh" ext
mkdir -p "$REPO/.local"
scratch="$(mktemp -d "$REPO/.local/core-api.XXXXXX")"
echo "Core API logs: $scratch"
python3 "$REPO/tests/run_core_api.py" "$REPO" "$RS/receiver" "$scratch"
