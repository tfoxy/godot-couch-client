#!/usr/bin/env bash
# Upload build/web to the site's Cloudflare Pages project, keeping the previous release's files.
# usage: deploy-web.sh [--dry-run] [--no-retain]
# An upload needs CLOUDFLARE_API_TOKEN and CLOUDFLARE_ACCOUNT_ID in the environment.
set -euo pipefail
exec python3 "$(dirname "${BASH_SOURCE[0]}")/deploy-web.py" "$@"
