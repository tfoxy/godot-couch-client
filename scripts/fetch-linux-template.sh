#!/usr/bin/env bash
# Extract the Linux release template from the digest-pinned official archive.
set -euo pipefail
[[ $# = 0 || ( $# = 1 && "$1" = --cached-only ) ]] || { echo "usage: $0 [--cached-only]" >&2; exit 2; }

EXPECTED_SHA256=b82e14a8372e07ac58abf333459175bbe2c156e2c66258390dcc7adb4900a535
TEMPLATE="${GRC_LINUX_TEMPLATE:-${HOME}/.cache/godot-render-stream/templates/4.8-stable/linux_release.x86_64}"
verify() {
  printf '%s  %s\n' "$EXPECTED_SHA256" "$1" | sha256sum -c --quiet -
}
if verify "$TEMPLATE" 2>/dev/null; then
  echo "linux template: $TEMPLATE sha256 $EXPECTED_SHA256 (cached)"
  exit 0
fi
if [[ ${1:-} = --cached-only ]]; then
  echo "Linux template missing or invalid at $TEMPLATE. Run $0 to install it." >&2
  exit 1
fi
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
curl -fsSL --retry 3 -o "$TEMP/t.tpz" \
  https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_export_templates.tpz
printf '%s  %s\n' b8469c093e25fab3b78c8e3e12474cd962550116ba363eac7bb83adc9c730c78 "$TEMP/t.tpz" | sha256sum -c --quiet -
unzip -q -j "$TEMP/t.tpz" '*/linux_release.x86_64' -d "$TEMP"
verify "$TEMP/linux_release.x86_64"
mkdir -p "$(dirname "$TEMPLATE")"
mv "$TEMP/linux_release.x86_64" "$TEMPLATE"
chmod +x "$TEMPLATE"
echo "linux template: $TEMPLATE sha256 $EXPECTED_SHA256 (downloaded)"
