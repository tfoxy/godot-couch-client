#!/usr/bin/env bash
# Exercise the shared settings schema validator against the format-2 and format-3 vectors.
set -euo pipefail
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
[[ $# == 0 ]] || { echo "usage: $0" >&2; exit 2; }
python3 "$repo/tests/test_settings_schema.py"
