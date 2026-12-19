#!/usr/bin/env bash
# Print the Android version name and code for a release build, as `name=<name>` and `code=<code>` lines
# (the format GitHub Actions reads from $GITHUB_OUTPUT).
#
#   scripts/release-version.sh tag v1.2.3          # name=1.2.3, code=1002003
#   scripts/release-version.sh dev <commit> <run>  # name=0.0.0-dev+<commit prefix>, code=<run>
#
# A tagged release's version code is major*1000000 + minor*1000 + patch, so codes grow with versions.
# Minor and patch stay below 1000, and the code must lie in Android's range 1..2100000000: v0.0.0 and
# anything above v2100.0.0 are refused. Only plain vX.Y.Z tags release. A dispatch build is a development build: its version
# code is the workflow run number, which grows with each run.
set -euo pipefail
usage() { echo "usage: $0 tag vX.Y.Z | $0 dev <commit> <run-number>" >&2; exit 2; }
case "${1:-}" in
  tag)
    [[ $# = 2 ]] || usage
    if [[ ! "$2" =~ ^v(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]]; then
      echo "release tags must be vX.Y.Z with minor and patch below 1000: $2" >&2; exit 1
    fi
    major="${BASH_REMATCH[1]}" minor="${BASH_REMATCH[2]}" patch="${BASH_REMATCH[3]}"
    code=$(( major * 1000000 + minor * 1000 + patch ))
    (( code >= 1 && code <= 2100000000 )) ||
      { echo "version code $code is outside Android's range 1..2100000000: $2" >&2; exit 1; }
    echo "name=${2#v}"
    echo "code=$code"
    ;;
  dev)
    [[ $# = 3 ]] || usage
    [[ "$2" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]] || { echo "invalid commit id: $2" >&2; exit 1; }
    [[ "$3" =~ ^[1-9][0-9]{0,9}$ ]] && (( $3 <= 2100000000 )) || { echo "invalid run number: $3" >&2; exit 1; }
    echo "name=0.0.0-dev+${2:0:12}"
    echo "code=$3"
    ;;
  *) usage ;;
esac
