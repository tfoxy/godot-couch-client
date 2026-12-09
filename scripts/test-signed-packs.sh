#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
mkdir -p "$repo/.local"
scratch="$(mktemp -d "$repo/.local/signed-packs.XXXXXX")"
editor="$(cd "$repo" && mise where godot@4.5.1-stable)/Godot_v4.5.1-stable_linux.x86_64"
echo "Signed pack logs: $scratch"
python3 "$repo/tests/run_signed_packs.py" "$repo" "$scratch" "$editor"
