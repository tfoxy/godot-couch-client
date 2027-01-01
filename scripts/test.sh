#!/usr/bin/env bash
# Run the tooling self-tests. Continue after a failure so the log lists every suite's result.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

tests=(
  test-install-agent-config.sh
  test-claude-guard.sh
  test-commit-msg-hook.sh
  test-collect-changelog.sh
  test-pre-commit-hook.sh
  test-pre-push-hook.sh
  test-check-public-tree.sh
  test-worktree-tools.py
  test-gen-dsh-config.py
  test-agents-override-hooks.sh
  test-core-ext.sh
  test-core-api.sh
  test-session-boundary.sh
  test-session-return.sh
  test-scan.sh
  test-core.sh
  test-signed-packs.sh
  test-settings-schema.sh
  ../tests/run_host_network.sh
  ../host/scripts/test.sh
  test-trust.sh
  test-stage-shell.py
  test-prepare-web.py
  test-design.py
  test-texts.py
  test-visible-texts.py
  test-language-layout.sh
  test-deploy-web.py
  test-release-version.sh
  test-web.sh
)

failures=0
for test_script in "${tests[@]}"; do
  printf '\n== %s ==\n' "$test_script"
  if ! "./$test_script"; then
    printf 'FAIL  %s\n' "$test_script" >&2
    failures=$((failures + 1))
  fi
done
printf '\nTooling suites: %s passed, %s failed\n' "$((${#tests[@]} - failures))" "$failures"
[ "$failures" -eq 0 ]
