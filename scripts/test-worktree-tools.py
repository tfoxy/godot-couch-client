#!/usr/bin/env python3
"""Isolated fixture checks for the worktree creator and administrator."""

from __future__ import annotations

import json
import fcntl
import os
import select
import shutil
import subprocess
import tempfile
import unittest
from contextlib import ExitStack
from pathlib import Path


SCRIPTS = Path(__file__).resolve().parent


DEPENDENCIES = ("godot-4.8-stable", "godot-docs-4.8", "godot-4.5.1-stable", "godot-docs-4.5", "godot-scenewire", "sts2-couch-coop")


class WorktreeToolsTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        parent = Path(self.temp.name)
        self.root = parent / "godot-couch-client"
        self.root.mkdir()
        for name in DEPENDENCIES:
            (parent / name).mkdir()
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.test")
        (self.root / ".gitignore").write_text(".worktrees/\nartifacts/\n")
        (self.root / "tracked.txt").write_text("base\n")
        installer = self.root / "scripts" / "install-agent-config.sh"
        installer.parent.mkdir()
        installer.write_text("#!/bin/sh\nexit 0\n")
        self.git("add", ".")
        self.git("commit", "-qm", "fixture")
        self.bin = parent / "bin"
        self.bin.mkdir()
        mise = self.bin / "mise"
        mise.write_text('#!/bin/sh\n[ "$#" = 2 ] && [ "$1" = trust ] && [ "$2" = mise.toml ]\n')
        mise.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}")

    def run_cmd(self, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
        result = subprocess.run(args, cwd=self.root, env=self.env, capture_output=True, text=True)
        if check and result.returncode:
            self.fail(f"{args}: {result.stdout}\n{result.stderr}")
        return result

    def git(self, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(["git", "-C", str(self.root), *args], check=True, capture_output=True, text=True)

    def create(self, name: str, check: bool = True) -> subprocess.CompletedProcess[str]:
        return self.run_cmd("bash", str(SCRIPTS / "create-worktree.sh"), name, check=check)

    def admin(self, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
        return self.run_cmd("python3", str(SCRIPTS / "worktree-admin.py"), *args, check=check)

    def test_creation_collision_and_rollback(self) -> None:
        self.create("first")
        wt = self.root / ".worktrees" / "first"
        self.assertTrue(wt.is_dir())
        for name in DEPENDENCIES:
            with self.subTest(dependency=name):
                self.assertTrue((wt / ".." / name).is_symlink())
                self.assertEqual((wt / ".." / name).resolve(), self.root.parent / name)
                self.assertNotEqual(self.create(name, check=False).returncode, 0)
        self.assertNotEqual(self.create("first", check=False).returncode, 0)
        (self.bin / "mise").write_text("#!/bin/sh\nexit 9\n")
        self.assertNotEqual(self.create("broken", check=False).returncode, 0)
        self.assertFalse((self.root / ".worktrees" / "broken").exists())
        self.assertNotIn("worktree/broken", self.git("branch", "--list").stdout)

    def test_same_name_runs_preserve_first_checkout(self) -> None:
        # Pause the winner before Git creates the checkout. The other process reaches
        # either the lock or (on an unlocked creator) its own worktree add.
        wrapper = self.bin / "git"
        wrapper.write_text("""#!/usr/bin/env bash
tool="${0##*/}"
if [[ "$tool" = flock && "$WORKTREE_RUN" = second ]] ||
   [[ "$tool" = git && "${3:-}" = worktree && "${4:-}" = add ]]; then
  printf 'ready\\n'
  read -r proceed
fi
if [[ "$tool" = flock ]]; then exec "$WORKTREE_REAL_FLOCK" "$@"; fi
exec "$WORKTREE_REAL_GIT" "$@"
""")
        wrapper.chmod(0o755)
        (self.bin / "flock").symlink_to(wrapper)
        env = dict(self.env, WORKTREE_REAL_GIT=shutil.which("git"), WORKTREE_REAL_FLOCK=shutil.which("flock"))

        with ExitStack() as processes:
            def start(run: str) -> subprocess.Popen[str]:
                process = processes.enter_context(subprocess.Popen(
                    ["bash", str(SCRIPTS / "create-worktree.sh"), "same"],
                    cwd=self.root, env=dict(env, WORKTREE_RUN=run),
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                ))
                processes.callback(process.kill)
                self.assertTrue(select.select([process.stdout], [], [], 10)[0], f"{run} did not reach gate")
                self.assertEqual(process.stdout.readline(), "ready\n")
                return process

            first = start("first")
            second = start("second")
            _, first_err = first.communicate("go\n", timeout=10)
            self.assertEqual(first.returncode, 0, first_err)
            checkout = self.root / ".worktrees" / "same"
            marker = checkout / "untracked.txt"
            marker.write_text("keep\n")
            _, second_err = second.communicate("go\n", timeout=10)
            self.assertNotEqual(second.returncode, 0)
            with self.subTest("checkout and untracked file survive", stderr=second_err.strip()):
                self.assertTrue(checkout.is_dir(), "the first checkout was removed")
                self.assertEqual(marker.read_text(), "keep\n")
            self.assertIn("worktree/same", self.git("branch", "--list").stdout)

    def test_configured_worktree_migration(self) -> None:
        source = self.root.parent / "old checkout"
        self.git("worktree", "add", "-b", "configured", str(source), "main")
        scripts = source / "scripts"
        for name in ("install-agent-config.sh", "gen-agents-override.sh", "gen-codex-config.py", "agent_config.py"):
            shutil.copy2(SCRIPTS / name, scripts / name)

        def install(checkout: Path) -> subprocess.CompletedProcess[str]:
            return subprocess.run(
                ["bash", str(checkout / "scripts/install-agent-config.sh")],
                env=dict(self.env, HOME=self.temp.name), capture_output=True, text=True, timeout=15,
            )

        def guard_command(checkout: Path) -> str:
            return subprocess.check_output(
                ["bash", "-c", 'printf "%q" "$1"', "bash", str(checkout / "scripts/claude-guard-bash.sh")],
                text=True,
            )

        first = install(source)
        self.assertEqual(first.returncode, 0, first.stderr)
        hooks_path = Path(".codex/hooks.json")
        hooks = json.loads((source / hooks_path).read_text())
        user_hook = {"type": "command", "command": "echo user hook"}
        hooks["hooks"]["PreToolUse"][0]["hooks"].append(user_hook)
        (source / hooks_path).write_text(json.dumps(hooks))

        self.admin("migrate", str(source), "--name", "configured", "--apply")
        moved = self.root / ".worktrees" / "configured"
        with self.subTest("stale guard removed during migration"):
            hooks = json.loads((moved / hooks_path).read_text())
            commands = [hook["command"] for group in hooks["hooks"]["PreToolUse"] for hook in group["hooks"]]
            self.assertNotIn(guard_command(source), commands)
        reinstalled = install(moved)
        self.assertEqual(reinstalled.returncode, 0, reinstalled.stderr)
        self.assertEqual((moved / ".claude/worktrees").resolve(strict=True), self.root / ".worktrees")
        hooks = json.loads((moved / hooks_path).read_text())
        entries = [hook for group in hooks["hooks"]["PreToolUse"] for hook in group["hooks"]]
        self.assertIn(user_hook, entries)
        self.assertEqual([entry["command"] for entry in entries if entry != user_hook], [guard_command(moved)])

        link = moved / ".claude/worktrees"
        foreign = self.root.parent / "foreign"
        foreign.mkdir()
        link.unlink()
        link.symlink_to(foreign)
        self.admin("migrate", str(moved), "--name", "foreign-link", "--apply")
        moved = self.root / ".worktrees" / "foreign-link"
        self.assertEqual((moved / ".claude/worktrees").resolve(strict=True), foreign)
        refused = install(moved)
        self.assertEqual(refused.returncode, 1)
        self.assertIn("points away from", refused.stderr)

    def test_dirty_migration_and_prune_guards(self) -> None:
        source = self.root.parent / "old-checkout"
        self.git("worktree", "add", "-b", "old", str(source), "main")
        (source / "tracked.txt").write_text("dirty\n")
        (source / "untracked.txt").write_text("keep\n")
        (source / "artifacts").mkdir()
        (source / "artifacts" / "result.json").write_text("{}\n")
        self.assertIn("MOVE", self.admin("migrate", str(source)).stdout)
        self.assertTrue(source.exists())
        self.admin("migrate", str(source), "--apply")
        moved = self.root / ".worktrees" / "old-checkout"
        self.assertFalse(source.exists())
        self.assertEqual((moved / "untracked.txt").read_text(), "keep\n")
        self.assertEqual((moved / "artifacts" / "result.json").read_text(), "{}\n")
        self.assertIn("dirty", self.admin("prune", str(moved), "--apply", "--evidence-reviewed").stdout)
        (moved / "tracked.txt").write_text("base\n")
        (moved / "untracked.txt").unlink()
        self.assertIn("ignored artifacts need review", self.admin("prune", str(moved), "--apply").stdout)
        self.git("worktree", "lock", str(moved))
        self.assertIn("locked", self.admin("prune", str(moved), "--apply", "--evidence-reviewed").stdout)
        self.git("worktree", "unlock", str(moved))
        sleeper = subprocess.Popen(["sleep", "20"], cwd=moved)
        try:
            self.assertIn("active PID", self.admin("prune", str(moved), "--apply", "--evidence-reviewed").stdout)
        finally:
            sleeper.terminate()
            sleeper.wait()
        self.admin("prune", str(moved), "--apply", "--evidence-reviewed")
        self.assertFalse(moved.exists())
        self.assertIn("old", self.git("branch", "--list").stdout)

    def test_only_one_clean_up_at_a_time(self) -> None:
        self.create("busy")
        wt = self.root / ".worktrees" / "busy"
        fd = os.open(wt, os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            for command in (("prune", str(wt)), ("migrate", str(wt), "--name", "moved")):
                with self.subTest(command=command[0]):
                    result = self.admin(*command, "--apply", check=False)
                    self.assertEqual(result.returncode, 1)
                    self.assertIn("another clean-up", result.stderr)
                    self.assertTrue((wt / "tracked.txt").exists())
        finally:
            os.close(fd)
        self.admin("migrate", str(wt), "--name", "moved", "--apply")
        self.admin("prune", str(wt.with_name("moved")), "--apply")
        self.assertFalse(wt.with_name("moved").exists())

    def test_nested_snapshot_is_excluded(self) -> None:
        snapshot = self.root.parent / "consumer" / ".worktrees" / "baseline" / "godot-couch-client"
        snapshot.parent.mkdir(parents=True)
        self.git("worktree", "add", "--detach", str(snapshot), "main")
        output = self.admin("prune", str(snapshot), "--apply").stdout
        self.assertIn("owned by another snapshot workflow", output)
        self.assertTrue(snapshot.exists())


if __name__ == "__main__":
    unittest.main()
