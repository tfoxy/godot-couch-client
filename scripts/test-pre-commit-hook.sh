#!/usr/bin/env bash
# Exercise the main-branch pre-commit hook against staged content in a fixture repository.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

git init -q -b main "$TMP"
cd "$TMP"
git config core.hooksPath "$ROOT/scripts/githooks"
git config core.whitespace blank-at-eol,blank-at-eof,space-before-tab

pass=0
fail=0
run() {
  local desc="$1" expected="$2" reason="${3:-}" branch="${4:-main}" status=0
  COMMIT_HOOK_BRANCH="$branch" git hook run pre-commit >"$TMP/out" 2>&1 || status=$?
  if [ "$status" -eq "$expected" ] && { [ -z "$reason" ] || grep -qF "$reason" "$TMP/out"; }; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL  %s (expected exit %s, got %s)\n' "$desc" "$expected" "$status" >&2
    cat "$TMP/out" >&2
  fi
}

run "empty index" 0
printf '# Clean\n' > 'test file.md'
git add -- 'test file.md'
run "clean staged document" 0

printf '# Trailing spaces  \n' > 'test file.md'
run "clean index, bad working tree" 0
git add -- 'test file.md'
run "trailing whitespace in staged document" 2 'test file.md:1: trailing whitespace'
run "feature branches can stage unfinished work" 0 '' feature/hook-test
printf '# Clean\n' > 'test file.md'
run "bad index, clean working tree" 2 'test file.md:1: trailing whitespace'

git rm -qf -- 'test file.md'
printf '<<<<<<< HEAD\nexisting line\n=======\nnew line\n>>>>>>> other\n' > project.godot
git add -- project.godot
run "conflict markers in staged project" 2 'project.godot:1: leftover conflict marker'

printf 'pre-commit hook self-test: %s checks passed, %s failures\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
