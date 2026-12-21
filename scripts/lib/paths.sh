#!/usr/bin/env bash
# Shared paths for entry points that use the Scenewire checkout.
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# The default sibling is resolved from the main checkout, so a linked worktree (which may live under
# .worktrees/ without the shared links create-worktree.sh adds) finds the same Scenewire checkout.
if [[ -z "${COUCHCLIENT_SCENEWIRE_ROOT:-}" ]]; then
  MAIN_CHECKOUT="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  MAIN_CHECKOUT="${MAIN_CHECKOUT%/.git}"
  [[ -n "$MAIN_CHECKOUT" && -d "$MAIN_CHECKOUT" ]] || MAIN_CHECKOUT="$REPO"
fi
SCENEWIRE="${COUCHCLIENT_SCENEWIRE_ROOT:-$MAIN_CHECKOUT/../godot-scenewire}"
if [[ ! -d "$SCENEWIRE/render-stream" ]]; then
  printf 'Scenewire checkout missing at %s. Set COUCHCLIENT_SCENEWIRE_ROOT.\n' "$SCENEWIRE" >&2
  exit 1
fi
SCENEWIRE="$(cd "$SCENEWIRE" && pwd -P)"
RS="$SCENEWIRE/render-stream"

# Licence and notice files every shell build ships under legal/ (scripts/stage-shell.py,
# scripts/godot-notices.gd and the adapter build's THIRD_PARTY_LICENSES.txt).
LEGAL_FILES=(LICENSE NOTICE scenewire/LICENSE scenewire/NOTICE godot/LICENSE godot/COPYRIGHT
  rs_core_ext/THIRD_PARTY_LICENSES.txt core_ext/THIRD_PARTY_LICENSES.txt)

require_adapter() {
  local library="$RS/receiver/ext/build/$1"
  if [[ ! -f "$library" ]]; then
    printf 'Missing adapter %s. Run %s.\n' "$library" "$RS/scripts/$2" >&2
    exit 1
  fi
}

# A staged script can be newer than the already-built extension. Check the required
# registered method names before shipping an adapter that can only play the base stream.
require_session_adapter() {
  local library="$RS/receiver/ext/build/$1" method
  if [[ ${COUCHCLIENT_LAYERED:-1} == 0 ]]; then return; fi
  for method in enable_parameters_only movement; do
    if ! LC_ALL=C grep -azFxq "$method" "$library"; then
      echo "Missing $method in $library. Rebuild the Scenewire adapter with $2." >&2
      exit 1
    fi
  done
  if ! grep -q 'var reject_resource_redirects:' "$RS/receiver/receiver.gd"; then
    echo "The selected receiver lacks session resource redirect controls." >&2
    exit 1
  fi
}
