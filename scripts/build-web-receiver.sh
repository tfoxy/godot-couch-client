#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib/paths.sh"
exec "$REPO/scripts/heavy.sh" web-receiver -- bash \
  "$SCENEWIRE/packages/render-stream-client/scripts/build-web.sh" "$REPO/web/public/receiver"
