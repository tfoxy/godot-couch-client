#!/usr/bin/env bash
# Rasterize the white icon sources for engines without runtime SVG support.
set -euo pipefail
icons="$(cd "$(dirname "${BASH_SOURCE[0]}")/../icons" && pwd -P)"
for source in "$icons"/*.svg; do
  rsvg-convert --width 96 --height 96 --output "${source%.svg}.png" "$source"
done
