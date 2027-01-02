#!/usr/bin/env bash
# Self-test for scripts/claude-guard-bash.sh. Two-sided: the must-allow half replays the command
# lines in docs/, because a guard that blocks a documented workflow is worse than no guard.
#
# Every case runs twice, once per HARNESS: the Claude Code envelope, and the Codex CLI envelope
# (extra fields, no $CLAUDE_PROJECT_DIR, and a cwd one level down inside the repo, because Codex
# hooks run in the session cwd rather than at the repo root). The same guard file is registered
# with both CLIs, so an envelope-shape difference that changes a verdict is a bug.
#
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPO="$PWD"
GUARD="$REPO/scripts/claude-guard-bash.sh"

pass=0; fail=0

verdict() { # verdict <cmd> [cwd] [claude|codex|agents]
  local cmd="$1" cwd="${2:-$REPO}" harness="${3:-claude}" out
  if [ "$harness" = codex ]; then
    # Codex runs the hook in the session cwd, which is routinely a subdirectory.
    if [ -d "$cwd/scripts" ]; then cwd="$cwd/scripts"; fi
    out="$(jq -n --arg c "$cmd" --arg d "$cwd" \
            '{hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,
              session_id:"0195f0de-0000-7000-8000-000000000000",
              turn_id:"turn_1",transcript_path:($d+"/.codex/transcript.jsonl"),
              permission_mode:"default",tool_use_id:"call_1",
              tool_input:{command:$c}}' \
          | env -u CLAUDE_PROJECT_DIR bash "$GUARD")"
  elif [ "$harness" = agents ]; then
    out="$(jq -n --arg c "$cmd" --arg d "$cwd" \
            '{hookEventName:"PreToolUse",cwd:$d,
              toolCall:{id:"call_1",name:"run_command",args:{CommandLine:$c}}}' \
          | env -u CLAUDE_PROJECT_DIR bash "$GUARD")"
  else
    out="$(jq -n --arg c "$cmd" --arg d "$cwd" \
            '{hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' \
          | bash "$GUARD")"
  fi
  if   printf '%s' "$out" | grep -qE '"(permissionDecision|decision)":[[:space:]]*"deny"'; then echo deny
  elif printf '%s' "$out" | grep -q 'additionalContext'; then echo warn
  else echo allow; fi
}

expect() { # expect <want> <cmd> [cwd]  — asserted under ALL three harnesses
  local want="$1" cmd="$2" cwd="${3:-$REPO}" got harness expected
  for harness in claude codex agents; do
    expected="$want"
    [ "$expected" = warn ] && [ "$harness" = agents ] && expected=allow
    got="$(verdict "$cmd" "$cwd" "$harness")"
    if [ "$got" = "$expected" ]; then pass=$((pass+1)); else
      fail=$((fail+1)); printf 'FAIL  [%s] want=%-5s got=%-5s  %s\n' "$harness" "$expected" "$got" "$cmd" >&2
    fi
  done
}

echo "== must block: xvfb-run =="
expect deny 'xvfb-run -a godot --path shell'
expect deny 'timeout 30s xvfb-run -a -s "-screen 0 1920x1080x24" godot'
expect deny 'env RUN=check /usr/bin/xvfb-run scripts/check-linux-shell.sh'
expect deny 'scripts/test.sh && xvfb-run --help'
expect allow 'echo "the runner uses private headless gamescope instead of xvfb-run"'

echo "== must block: force-adding the private companion =="
expect deny 'git add -f private'
expect deny 'git add --force private/AGENTS.md'
expect deny 'git add -fA ./private'
expect deny 'git -C /tmp/x add -f -- private/docs'
expect deny 'cd x && git add -f private/'
expect deny "git add -f 'private/x y'"
echo "== must allow: other adds =="
expect allow 'git add private'
expect allow 'git add -f privateer.md'
expect allow 'git add -f docs/private/x'
expect allow 'git -C private add -f .'
expect allow 'git add -A'
expect allow 'git commit -m "git add -f private"'

echo "== must block: loops polling a self-matching pgrep -f =="
expect deny 'while pgrep -f "codex_task.py gate pacing --model" >/dev/null; do sleep 15; done; head x'
expect deny 'until ! pgrep -af foo; do sleep 1; done'
expect deny "timeout 3 bash -c 'while pgrep -f probe >/dev/null; do sleep 1; done'"
expect deny 'while pkill -0 -f server; do sleep 1; done'
echo "== must warn: one-shot pgrep -f =="
expect warn 'pgrep -af "codex_task.py gate|claude -p" | cut -c1-150'
expect warn 'pkill -f my-server'
echo "== must allow: other process waits =="
expect allow 'while pgrep -x godot >/dev/null; do sleep 1; done'
expect allow 'tail --pid=123 -f /dev/null'
expect allow 'git log --grep pgrep'

echo "== must allow =="
expect allow 'mise exec -- godot --version'
expect allow 'mise exec -- godot --headless --path shell --check-only -s shell.gd'
expect allow 'scripts/test.sh'
expect allow 'scripts/build-android-shell.sh'
expect allow 'scripts/check-linux-shell.sh'
expect allow 'bash scripts/install-agent-config.sh'

echo "== must warn: git push =="
expect warn 'git push'
expect warn 'git push origin main'
expect warn 'git push --tags'
expect warn 'git push origin v1.2.3'
expect warn 'git -C .worktrees/x push origin HEAD:main'
expect warn 'git -C /tmp/y push origin feature'
expect warn 'cd x && git push'
expect warn 'scripts/test.sh; git push origin topic'
expect warn '(git push)'
expect warn 'git push --force origin topic'
expect warn 'git push origin topic'
expect warn 'env GIT_SSH=x git -c core.x=y push origin topic'

strong() { # strong <yes|no> <cmd> — check the wording of the stronger warning
  local want="$1" cmd="$2" out has_strong
  out="$(jq -n --arg c "$cmd" --arg d "$REPO" '{cwd:$d,tool_input:{command:$c}}' | bash "$GUARD")"
  if printf '%s' "$out" | grep -q 'can trigger a release'; then has_strong=yes; else has_strong=no; fi
  if [ "$has_strong" = "$want" ]; then pass=$((pass+1)); else
    fail=$((fail+1)); printf 'FAIL  strong-text want=%s got=%s  %s\n' "$want" "$has_strong" "$cmd" >&2
  fi
}
for c in 'git push' 'git push origin' 'git push origin main' 'git push origin HEAD:main' \
         'git push origin refs/heads/master' 'git push --tags' 'git push origin v1.2.3' \
         'git push --follow-tags origin topic' 'git push origin refs/tags/x' 'git push --mirror' \
         'git push --all' 'git push --force origin topic' 'git push -f origin topic' \
         'git push --force-with-lease origin topic' 'git push origin +topic'; do
  strong yes "$c"
done
for c in 'git push origin topic' 'git push -u origin topic' 'git -C /tmp/y push origin feature'; do
  strong no "$c"
done

echo "== must allow: non-push git =="
expect allow 'git status'
expect allow 'git log --grep push'
expect allow 'git stash push -m wip'
expect allow 'echo pushing'
expect allow 'git pull'

echo "== must allow: command lines in docs/ =="
harvested=0; flagged=0
while IFS= read -r line; do
  harvested=$((harvested+1))
  for harness in claude codex agents; do
    if [ "$(verdict "$line" "$REPO" "$harness")" = deny ]; then
      flagged=$((flagged+1))
      printf 'FAIL  [%s] guard denies a documented command: %s\n' "$harness" "$line" >&2
    fi
  done
done < <(
  awk '/^```/{inblock=!inblock; next} inblock' docs/*.md README.md AGENTS.md 2>/dev/null \
  | sed 's/^[[:space:]]*//' \
  | grep -E '^(bash|git|godot|mise|python3|xvfb-run)([[:space:]]|$)|^scripts/' \
  | sort -u
)
fail=$((fail+flagged))
echo "  replayed $harvested documented command lines under 3 harnesses, $flagged false positives"

echo
if [ "$fail" -eq 0 ]; then echo "guard self-test: $pass checks passed, 0 failures"
else echo "guard self-test: $pass passed, $fail FAILED" >&2; exit 1; fi
