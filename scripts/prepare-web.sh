#!/usr/bin/env bash
# Prepare static files only. No hosting account or deployment credentials are used.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
if [[ $# == 0 ]]; then
  [[ ! -L web && ! -L web/dist && ! -L web/public && ! -L web/public/receiver ]] || {
    echo 'Refusing linked web build directories' >&2
    exit 1
  }
  scripts/heavy.sh prepare-web -- bash -ec '
    mise exec -- pnpm --dir web install --frozen-lockfile
    bash scripts/lib/ensure-core.sh wasm
    mise exec -- pnpm --dir web build
  '
elif [[ $# != 1 || "$1" != --from-dist ]]; then
  echo "usage: $0 [--from-dist]" >&2
  exit 2
fi
python3 scripts/prepare-web.py
