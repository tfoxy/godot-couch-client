#!/usr/bin/env bash
# PreToolUse(Bash) guard for godot-couch-client.
#
# Contract (https://code.claude.com/docs/en/hooks.md):
#   stdin = hook JSON, bash command at .tool_input.command
#   deny  = exit 0 + {"hookSpecificOutput":{"hookEventName":"PreToolUse",
#                     "permissionDecision":"deny","permissionDecisionReason":"..."}}
#   warn  = exit 0 + {"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"..."}}
# PreToolUse hooks fire in ALL permission modes, including bypassPermissions.
#
# Self-test: scripts/test-claude-guard.sh

set -uo pipefail

payload="$(cat)"
is_agents_hook=false
if printf '%s' "$payload" | jq -e '.toolCall != null' >/dev/null 2>&1; then
  is_agents_hook=true
  cmd="$(printf '%s' "$payload" | jq -r '.toolCall.args.CommandLine // ""')"
else
  cmd="$(printf '%s' "$payload" | jq -r '.tool_input.command // ""')"
fi
[ -n "$cmd" ] || exit 0

deny() {
  if $is_agents_hook; then
    jq -n --arg r "$1" '{decision:"deny",reason:$r}'
  else
    jq -n --arg r "$1" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
  fi
  exit 0
}
warn() {
  if ! $is_agents_hook; then
    jq -n --arg c "$1" \
      '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$c}}'
  fi
  exit 0
}
has() { printf '%s' "$cmd" | grep -Eq "$1"; }

# ---------------------------------------------------------------------------------------------
# 1. BLOCK: Xvfb. Rendered checks use the repository's private headless gamescope runner.
# ---------------------------------------------------------------------------------------------
if has '(^|[[:space:];&|(`])([^[:space:];&|()]*/)?xvfb-run([[:space:];&|)]|$)'; then
  deny "Do not run \`xvfb-run\` here. Use the repo's desktop check for rendered runs or Godot --headless for script checks."
fi

# ---------------------------------------------------------------------------------------------
# BLOCK: a while/until loop polling `pgrep -f` / `pkill -f`. The pattern is also in the command
#     line of the `bash -c` process running the loop, so it matches itself and the loop never exits.
#     (The same rule lives in the user-level ~/.claude/hooks/guard-self-pgrep.sh; this copy reaches
#     Codex workers, which run only this guard.)
# ---------------------------------------------------------------------------------------------
pgrep_full_re='(^|[[:space:];&|(`$"'"'"'])(pgrep|pkill)([[:space:]]+-[A-Za-z0-9]+)*[[:space:]]+(-[A-Za-z]*f[A-Za-z]*|--full)([[:space:]]|$)'
pgrep_loop_re='(^|[[:space:];&|(`"'"'"'])(while|until)[[:space:]]'
if has "$pgrep_full_re" && has "$pgrep_loop_re"; then
  deny "Refusing: this loop polls \`pgrep -f\`/\`pkill -f\` with a pattern that is also in this command's own command line, so it matches itself and never exits. Wait on the process itself instead:
  - you started it here:            cmd & pid=\$!; ...; wait \$pid   (or: tail --pid=\$pid -f /dev/null)
  - started earlier, PID known:     tail --pid=<PID> -f /dev/null
  - a tool with its own wait:       e.g. codex_task.py wait <name>
  - match by exact process name:    pgrep -x <name>   (no -f, so the shell's argv is not searched)"
fi

# --- private companion guard (begin) ----------------------------------------------------------
# BLOCK: force-adding the private companion. private/ (a worktree's `private` link) is gitignored
# because this repository is public; `git add -f` is the one way it gets committed anyway.
# `git` in command position, global options, `add`, a -f/--force flag (alone or in a short-flag
# cluster such as -fA) and a pathspec that is private or under it. `git -C private add -f …`
# works inside the private repository itself and is not matched: its pathspec is not `private`.
# ---------------------------------------------------------------------------------------------
git_opt_pc='((-C|-c|--git-dir|--work-tree|--namespace|--exec-path)[[:space:]]+[^[:space:];&|()]+|--[A-Za-z-]+(=[^[:space:];&|()]+)?|-[pP])[[:space:]]+'
git_add_re="(^|[[:space:];&|(])git[[:space:]]+(${git_opt_pc})*add([[:space:]][^;&|)]*)?"
while IFS= read -r add_args; do
  add_args=" ${add_args#*add}"
  if printf '%s\n' "$add_args" | grep -Eq '[[:space:]](--force|-[A-Za-z]*f[A-Za-z]*)([[:space:]]|$)' \
     && printf '%s\n' "$add_args" | grep -Eq "[[:space:]]['\"]?(\./|:/|:\(top\))?private(/[^[:space:]]*)?['\"]?([[:space:]]|\$)"; then
    deny "Refusing \`git add --force\` of private/: it is the gitignored private companion (or a worktree's link to it), and this repository is public. Commit private material inside private/ itself (\`git -C private add …\`), never here."
  fi
done < <(printf '%s' "$cmd" | grep -Eo "$git_add_re")
# --- private companion guard (end) ------------------------------------------------------------

# ---------------------------------------------------------------------------------------------
# 2. WARN: `git push` requires an explicit user request. Warn, never block.
#    `git` in command position (a quoted `echo git push` also warns — acceptable for a warning),
#    then global options (-C dir, -c k=v, --git-dir=…, --no-pager, …), then `push` as a word.
#    `git stash push` and `git log --grep push` do not match: the subcommand must be `push`.
# ---------------------------------------------------------------------------------------------
git_opt='((-C|-c|--git-dir|--work-tree|--namespace|--exec-path)[[:space:]]+[^[:space:];&|()]+|--[A-Za-z-]+(=[^[:space:];&|()]+)?|-[pP])[[:space:]]+'
git_push_re="(^|[[:space:];&|(])git[[:space:]]+(${git_opt})*push([[:space:];&|)]|\$)"
if has "$git_push_re"; then
  # The push's own arguments: from `push` up to the next command separator.
  push_args="$(printf '%s' "$cmd" | grep -Eo "${git_push_re}[^;&|)]*" | head -n1 | sed -E 's/^.*[[:space:]]push//')"
  strong=0
  # main/master, tags, mirror/all, force, or a bare push (which pushes the current branch).
  printf '%s\n' "$push_args" | grep -Eq '(^|[[:space:]:/+])(main|master)([[:space:]]|$)' && strong=1
  printf '%s\n' "$push_args" | grep -Eq '(--tags|--follow-tags|refs/tags/|[[:space:]:]v[0-9])' && strong=1
  printf '%s\n' "$push_args" | grep -Eq '(--mirror|--all|--force|[[:space:]]-[A-Za-z]*f[A-Za-z]*([[:space:]]|$)|[[:space:]]\+[^[:space:]])' && strong=1
  printf '%s\n' "$push_args" | grep -Eq '^([[:space:]]+-[^[:space:]]*)*([[:space:]]+[^[:space:]-][^[:space:]]*)?[[:space:]]*$' && strong=1
  if [ "$strong" -eq 1 ]; then
    warn "STOP: this \`git push\` may touch main, a tag, or force-update a ref (a bare \`git push\`/\`git push origin\` pushes the CURRENT branch, which may be main). A version tag push can trigger a release. Push only when the user asked for it in this session."
  fi
  warn "Push only when the user asked for it in this session."
fi

# ---------------------------------------------------------------------------------------------
# WARN: a one-shot `pgrep -f` / `pkill -f` also matches the calling shell.
# ---------------------------------------------------------------------------------------------
if has "$pgrep_full_re"; then
  warn "\`pgrep -f\`/\`pkill -f\` also matches the shell running this command (its command line contains the pattern): pgrep lists it, pkill would kill it. Filter out \$\$ and its parent, use \`pgrep -x <name>\`, or check a known PID."
fi

exit 0
