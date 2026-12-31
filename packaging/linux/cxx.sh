#!/usr/bin/env bash
# g++ 12 of Ubuntu 22.04, for use as CXX in Scenewire's build-rs-core-ext.sh. Where that compiler is
# the system's own (the release runner), it runs directly; elsewhere in a container without network.
set -euo pipefail
if [[ "$(. /etc/os-release && echo "$ID-$VERSION_ID")" == ubuntu-22.04 ]]; then exec g++-12 "$@"; fi
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
image="godot-couch-cxx:$(sha256sum "$here/compiler.Dockerfile" | cut -c1-16)"
docker image inspect "$image" >/dev/null 2>&1 || docker build -q -t "$image" - < "$here/compiler.Dockerfile" >&2
root="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"
root="${COUCHCLIENT_CXX_ROOT:-$root}"
# Rootless Docker maps the container's root to the caller, so files get the right owner either way.
user="$(id -u):$(id -g)"
if [[ "$(docker info --format '{{.SecurityOptions}}')" == *rootless* ]]; then user=0:0; fi
exec docker run --rm --network none --user "$user" -v "$root:$root" -w "$PWD" "$image" g++-12 "$@"
