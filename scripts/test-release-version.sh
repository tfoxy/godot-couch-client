#!/usr/bin/env bash
# Self-test for release-version.sh: the version code rule and the tags it refuses.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
passed=0
failed=0
expect() {
  local want="$1" got
  shift
  if got="$(./release-version.sh "$@" 2>/dev/null)" && [[ "$got" = "$want" ]]; then
    passed=$((passed + 1)); echo "PASS  $*"
  else
    failed=$((failed + 1)); echo "FAIL  $*: got '${got:-}'"
  fi
}
refuse() {
  if ./release-version.sh "$@" > /dev/null 2>&1; then
    failed=$((failed + 1)); echo "FAIL  $* was accepted"
  else
    passed=$((passed + 1)); echo "PASS  refuses $*"
  fi
}
commit="$(printf 'ab%.0s' {1..32})"
expect $'name=0.1.0\ncode=1000' tag v0.1.0
expect $'name=1.2.3\ncode=1002003' tag v1.2.3
expect $'name=0.0.1\ncode=1' tag v0.0.1
expect $'name=2099.999.999\ncode=2099999999' tag v2099.999.999
expect $'name=2100.0.0\ncode=2100000000' tag v2100.0.0
expect $'name=0.0.0-dev+abababababab\ncode=42' dev "$commit" 42
refuse tag 1.2.3
refuse tag v1.2
refuse tag v1.2.3-rc.1
refuse tag v01.2.3
refuse tag v1.1000.0
refuse tag v0.0.0
refuse tag v2100.0.1
refuse tag v2101.0.0
refuse dev "$commit" 0
refuse dev not-a-commit 1
refuse other
echo "release-version cases: $passed passed, $failed failed, 0 skipped"
[[ "$failed" = 0 ]]
