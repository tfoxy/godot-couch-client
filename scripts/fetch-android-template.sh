#!/usr/bin/env bash
# Install the non-mono Android templates from the pinned official Godot archive.
set -euo pipefail
[[ $# = 0 || ( $# = 1 && "$1" = --cached-only ) ]] || { echo "usage: $0 [--cached-only]" >&2; exit 2; }
DEST="${GRC_ANDROID_TEMPLATES:-${HOME}/.local/share/godot/export_templates/4.8.stable}"
FILES=(android_debug.apk android_release.apk android_source.zip)
verify() {
  (cd "$DEST" && sha256sum -c --quiet - <<'SHA'
1814b37b1cb96da6ea6215fefeba2fe48c352f6c1c1a082493dc2bd2031cb023  android_debug.apk
6318a9e7dc145a42da13f5223402efc3012dac2bafab33844ffcf4b876e34e48  android_release.apk
2080fcfd2ce973b4bf3553caf114ee4b5be013983cd82ca3ddd89a9d09305be1  android_source.zip
SHA
  )
}
if verify 2>/dev/null; then
  printf 'android templates: %s (cached)\n' "$DEST"
  exit 0
fi
if [[ "${1:-}" = --cached-only ]]; then
  printf 'Android templates missing or invalid at %s. Run %s to install them.\n' "$DEST" "$0" >&2
  exit 1
fi
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
curl -fsSL --retry 3 -o "$TEMP/t.tpz" \
  https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_export_templates.tpz
printf '%s  %s\n' b8469c093e25fab3b78c8e3e12474cd962550116ba363eac7bb83adc9c730c78 "$TEMP/t.tpz" |
  sha256sum -c --quiet -
for name in "${FILES[@]}"; do
  unzip -q -j "$TEMP/t.tpz" "templates/$name" -d "$TEMP"
done
mkdir -p "$DEST"
for name in "${FILES[@]}"; do mv "$TEMP/$name" "$DEST/$name"; done
verify
printf 'android templates: %s (downloaded, official archive sha256 verified)\n' "$DEST"
(cd "$DEST" && sha256sum "${FILES[@]}")
