#!/usr/bin/env bash
# Install the macOS export template from the pinned official archive. Godot 4.8 has no universal binary:
# macos.zip holds one binary for arm64 and one for x86_64, and the exporter picks from it.
set -euo pipefail

EXPECTED_MACOS_TEMPLATE_SHA256="f96640cbbf5c126cd32f021459a08635e184aa04a7d98aabf10cbaec97946197"
MACOS_TEMPLATE="${GRC_MACOS_TEMPLATE:-${HOME}/.cache/godot-render-stream/templates/4.8-stable/macos.zip}"

verify() {
	[[ -f "$MACOS_TEMPLATE" ]] &&
		printf '%s  %s\n' "$EXPECTED_MACOS_TEMPLATE_SHA256" "$MACOS_TEMPLATE" | sha256sum -c --quiet -
}

if [[ -e "$MACOS_TEMPLATE" ]]; then
	verify
	printf 'macos template: %s sha256 %s (cached)\n' "$MACOS_TEMPLATE" "$EXPECTED_MACOS_TEMPLATE_SHA256"
	exit 0
fi

CACHE_DIR="$(dirname "$MACOS_TEMPLATE")"
mkdir -p "$CACHE_DIR"
TEMP="$(mktemp -d "$CACHE_DIR/.macos-template.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT
curl -fsSL --retry 3 -o "$TEMP/t.tpz" \
	https://github.com/godotengine/godot/releases/download/4.8-stable/Godot_v4.8-stable_export_templates.tpz
printf '%s  %s\n' b8469c093e25fab3b78c8e3e12474cd962550116ba363eac7bb83adc9c730c78 "$TEMP/t.tpz" |
	sha256sum -c --quiet -
unzip -q -j -o "$TEMP/t.tpz" '*/macos.zip' -d "$TEMP"
printf '%s  %s\n' "$EXPECTED_MACOS_TEMPLATE_SHA256" "$TEMP/macos.zip" | sha256sum -c --quiet -
mv "$TEMP/macos.zip" "$MACOS_TEMPLATE"
printf 'macos template: %s sha256 %s (downloaded)\n' "$MACOS_TEMPLATE" "$EXPECTED_MACOS_TEMPLATE_SHA256"
