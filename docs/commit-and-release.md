# Commits and releases

Couch Client uses Conventional Commits and one commit per coherent change on `main`.

## Commit messages

```text
type(scope)!: imperative subject, <=72 chars, no trailing period

Optional body explaining what changed and why, wrapped at <=100 columns.

Changelog: One sentence describing the change for a user or integrator.
```

The scope is optional. Use an area such as `shell`, `packs`, or `tooling`. Mark a breaking change with
`!` and explain what breaks in a `BREAKING CHANGE:` footer.

| Type | Use | Changelog trailer |
| --- | --- | --- |
| `feat` | A capability users or integrators can use | Required |
| `fix` | A defect users or integrators could encounter | Required |
| `perf` | A measured speed or memory improvement | Required |
| `refactor` | An internal change that preserves behaviour | Optional |
| `docs` | Documentation updates | Optional |
| `test` | Tests, fixtures, and validation tooling | Optional |
| `build` | Build scripts, dependencies, and packaging | Optional |
| `ci` | CI and release workflows | Optional |
| `chore` | Other maintenance | Optional |

Use `Changelog: none` when the change has no user-visible effect. Write release notes in terms of
what changes for someone running the client or integrating with it. Use an optional
`Refs: godot-scenewire@<sha>` trailer for linked changes across repositories.

```text
fix(packs): report invalid pack metadata when mounting

Show the validation error so operators can identify a pack they need to rebuild.

Changelog: Couch Client reports invalid pack metadata when a pack fails to mount.
```

## Branches and hooks

Run `scripts/install-agent-config.sh` to install the Git hooks and commit template. The hooks use
each worktree's copy of `scripts/githooks`. On `main`, `commit-msg` validates the message and
`pre-commit` checks staged additions for whitespace errors and unresolved conflict markers.
Feature branches can carry draft commits.

Commit a self-contained change directly to `main`. For longer work, commit on a branch and squash
it into one commit with a fresh message.

```sh
git switch main
git merge --squash my-branch
git commit
```

## Public tree check

Run `python3 scripts/check-public-tree.py` to check the staged tree. The pre-push hook rejects denied
paths in the pushed tip and when any pushed commit adds or changes a denied path. It applies the
Markdown allowlist and personal-data text rules only to the pushed tip.

For each new public Markdown file, add an `allow-md` entry to `scripts/public-tree.conf` in the same
commit. Keep internal investigations, plans, device details, and agent configuration in the private
companion.

## Preparing release notes

1. Run `scripts/collect-changelog.sh` to draft release notes from the trailers since the last tag.
   Review any listed `feat`, `fix`, and `perf` commits that are missing a trailer.
2. Edit the draft into a `## [x.y.z] - YYYY-MM-DD` section in `CHANGELOG.md`.
3. Run `scripts/changelog-section.sh x.y.z` to verify that the section exists and has content.
4. Commit the release as `chore(release): vx.y.z`. Use an annotated tag and sign it when a signing
   key is configured.

Branch pushes, tag creation, and tag pushes require an explicit request.
