#!/usr/bin/env bash
# Feed the hook the same ref records Git would send, using only local fixture commits.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

R="$TMP/repo"
git init -q -b main "$R"
git -C "$R" config user.email fixture@example.test
git -C "$R" config user.name Fixture
git -C "$R" config commit.gpgsign false
mkdir -p "$R/scripts/githooks" "$R/docs"
cp "$ROOT/scripts/check-public-tree.py" "$R/scripts/"
cp "$ROOT/scripts/githooks/pre-push" "$ROOT/scripts/githooks/commit-msg" "$R/scripts/githooks/"
printf 'deny docs/agents/**\ndeny **/*-handoff.md\nallow-md README.md\n' >"$R/scripts/public-tree.conf"
printf '# Readme\n' >"$R/README.md"
git -C "$R" config core.hooksPath scripts/githooks
git -C "$R" add -A
git -C "$R" commit -qm 'chore: initialize fixture'

pass=0
fail=0
ok() {
  local desc="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  %s\n' "$desc" >&2
  fi
}

pre_push() {
  printf '%s\n' "$@" | (
    cd "$R"
    "$(git config core.hooksPath)/pre-push" origin local-fixture
  ) >"$TMP/out" 2>&1
}

base="$(git -C "$R" rev-parse HEAD)"
zeros="${base//?/0}"
clean_record="refs/heads/main $base refs/heads/main $zeros"
ok 'a clean ref passes' pre_push "$clean_record"
ok 'the hook scanned the clean tree' grep -qF 'check-public-tree: clean' "$TMP/out"
git -C "$R" update-ref refs/remotes/origin/main "$base"

git -C "$R" switch -qc topic
printf '# Temporary handoff\n' >"$R/docs/x-handoff.md"
git -C "$R" add -- docs/x-handoff.md
git -C "$R" commit -qm 'chore: add handoff'
bad="$(git -C "$R" rev-parse HEAD)"
bad_record="refs/heads/topic $bad refs/heads/topic $zeros"
rc=0
pre_push "$bad_record" || rc=$?
ok 'a ref whose tree has a denied file is refused' test "$rc" -eq 1
ok 'the refusal names the denied file' grep -qF '[deny] docs/x-handoff.md' "$TMP/out"
ok 'the hook reports the refusal' grep -qF 'pre-push: refused' "$TMP/out"

git -C "$R" rm -q -- docs/x-handoff.md
git -C "$R" commit -qm 'chore: drop handoff'
tip="$(git -C "$R" rev-parse HEAD)"
rc=0
pre_push "refs/heads/topic $tip refs/heads/topic $base" || rc=$?
ok 'a range that added a denied file is refused even when the tip is clean' test "$rc" -eq 1
ok 'the refusal identifies the historical path' grep -qF 'docs/x-handoff.md: added or changed by' "$TMP/out"

git -C "$R" switch -qc clean main
printf '# Updated readme\n' >"$R/README.md"
git -C "$R" commit -qam 'chore: update readme'
clean_tip="$(git -C "$R" rev-parse HEAD)"
new_record="refs/heads/clean $clean_tip refs/heads/clean $zeros"
ok 'a clean new branch passes' pre_push "$new_record"
ok 'a branch deletion passes even if the deleted ref had a denied file' \
  pre_push "(delete) $zeros refs/heads/topic $bad"
ok 'deletion checks no trees' test ! -s "$TMP/out"
ok 'several clean refs pass' pre_push "$clean_record" "$new_record"
rc=0
pre_push "$bad_record" "$new_record" || rc=$?
ok 'one bad ref is enough to fail a multi-ref request' test "$rc" -eq 1
ok 'the next ref was also checked' grep -qF "check-public-tree: push ${clean_tip:0:12}" "$TMP/out"
ok 'the installed commit-msg hook is executable' test -x "$R/scripts/githooks/commit-msg"
ok 'the installed pre-push hook is executable' test -x "$R/scripts/githooks/pre-push"
ok 'the pre-push hook is POSIX sh' sh -n "$ROOT/scripts/githooks/pre-push"

printf 'pre-push hook self-test: %s checks passed, %s failures\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
