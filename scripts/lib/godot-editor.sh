#!/usr/bin/env bash
# Print the path of the non-mono Godot editor that builds and tests the app.
#   COUCHCLIENT_GODOT   another editor binary, for example a CI download or an engine version under trial.
#   --pinned            refuse an editor that is not the official build of the pinned version. The app
#                       builds pass it, because the export templates are pinned to the same version.
# Call it before setting XDG_DATA_HOME: mise finds its installs there.
set -euo pipefail
version=4.8
editor="${COUCHCLIENT_GODOT:-}"
if [[ -z "$editor" ]]; then
  cd "$(dirname "${BASH_SOURCE[0]}")/../.."
  # The name of the binary depends on the mise version that installed it.
  install="$(mise where "godot@$version-stable")"
  editor="$install/bin/godot"
  [[ -x "$editor" ]] || editor="$install/Godot_v$version-stable_linux.x86_64"
fi
[[ -x "$editor" ]] || { echo "no Godot editor at $editor" >&2; exit 1; }
if [[ "${1:-}" = --pinned && "$("$editor" --version)" != "$version".stable.official.* ]]; then
  echo "non-mono Godot $version required: $editor" >&2
  exit 1
fi
printf '%s\n' "$editor"
