#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
mkdir -p "$repo/.local"
scratch="$(mktemp -d "$repo/.local/signed-packs.XXXXXX")"
editor="$("$repo/scripts/lib/godot-editor.sh")"
echo "Signed pack logs: $scratch"
python3 "$repo/tests/run_signed_packs.py" "$repo" "$scratch" "$editor"
