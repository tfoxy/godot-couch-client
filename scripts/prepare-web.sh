#!/usr/bin/env bash
# Prepare static files only. No hosting account or deployment credentials are used.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
from_dist=0
options=()
for arg in "$@"; do
  case "$arg" in
    --from-dist) from_dist=1 ;;
    --recovery) options+=(--recovery) ;;
    *) echo "usage: $0 [--from-dist] [--recovery]" >&2; exit 2 ;;
  esac
done
if [[ $from_dist == 0 ]]; then
  [[ ! -L web && ! -L web/dist && ! -L web/public && ! -L web/public/receiver && ! -L web/public/icons && ! -L web/public/manifest.webmanifest && ! -L web/public/licenses.txt ]] || {
    echo 'Refusing linked web build directories' >&2
    exit 1
  }
  scripts/heavy.sh prepare-web -- bash -ec '
    mise exec -- pnpm --dir web install --frozen-lockfile
    bash scripts/lib/ensure-core.sh wasm
    mise exec -- pnpm --dir web build
  '
fi
python3 scripts/prepare-web.py "${options[@]}"
