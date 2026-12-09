#!/usr/bin/env bash
# Shared paths for entry points that use the Scenewire checkout.
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
SCENEWIRE="${COUCHCLIENT_SCENEWIRE_ROOT:-$REPO/../godot-scenewire}"
if [[ ! -d "$SCENEWIRE/render-stream" ]]; then
  printf 'Scenewire checkout missing at %s. Set COUCHCLIENT_SCENEWIRE_ROOT.\n' "$SCENEWIRE" >&2
  exit 1
fi
SCENEWIRE="$(cd "$SCENEWIRE" && pwd -P)"
RS="$SCENEWIRE/render-stream"

require_adapter() {
  local library="$RS/receiver/ext/build/$1"
  if [[ ! -f "$library" ]]; then
    printf 'Missing adapter %s. Run %s.\n' "$library" "$RS/scripts/$2" >&2
    exit 1
  fi
}
