# Commits and releases

Couch Client uses Conventional Commits and one commit per coherent change on `main`.

## Commit messages

```text
type(scope)!: imperative subject, <=72 chars, no trailing period

Optional body explaining what changed and why, wrapped at <=100 columns.

Changelog: One sentence describing the change for a user or integrator.
```

The scope is optional. Use an area such as `shell`, `session`, or `tooling`. Mark a breaking change with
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

Indent the continuation lines of a wrapped trailer. Each `Changelog:` trailer becomes one entry, so a
commit can carry several.

```text
fix(session): report invalid profile metadata when joining

Show the validation error so operators can identify a host profile they need to correct.

Changelog: Couch Client reports invalid metadata when a session profile is refused.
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

## Release builds

Only a tag creates a release. Pushing a `vX.Y.Z` tag runs `.github/workflows/release.yml`, which:

1. refuses the tag when `scripts/changelog-section.sh X.Y.Z` finds no notes;
2. builds [the app's own Godot engine](../engine/README.md) in a job without the release key, or takes
   the template of an earlier run from the workflow cache;
3. builds the receiver adapters from the Scenewire commit pinned in `release-dependencies.json`;
4. exports the arm64 APK with the official Godot 4.8 editor and that template, with a debug-stripped
   copy of the adapter, signed with the release keystore;
5. checks that the release certificate signed it;
6. refuses to replace an existing release;
7. attests the APK and publishes a GitHub Release with `couch-client-X.Y.Z-arm64.apk`, `build.json` and
   `SHA256SUMS`, using the changelog section as the notes.

Only plain `vX.Y.Z` tags release, with minor and patch below 1000, from `v0.0.1` to `v2100.0.0`
(Android's version code range). Commits on `main` never release.

Run the workflow by hand (`workflow_dispatch`) to prove the pipeline without releasing. It runs the same
build as a development build, signed with the release key, and uploads the same three files as a
workflow artifact. A run on `main` also fills the engine cache for the next tag, which sees only the
caches of `main` and its own. GitHub drops a cache that nothing used for 7 days; the tag then compiles
the engine itself.

`scripts/release-version.sh` computes the Android version:

| Build | `versionName` | `versionCode` |
| --- | --- | --- |
| Tag `vX.Y.Z` | `X.Y.Z` | `X * 1000000 + Y * 1000 + Z` |
| Manual dispatch | `0.0.0-dev+<commit prefix>` | the workflow run number |
| Local build | `0.0.0-dev+<commit>` | `1` |

The version is stamped into the staged preset only. The tracked `shell/export_presets.cfg` and
`shell/project.godot` stay at `0.0.0`. To build against a newer Scenewire, update the commit in
`release-dependencies.json` to one on Scenewire's `main`.

## Web site

The release workflow does not publish the web site. Build it with `scripts/prepare-web.sh`, then
upload it with `scripts/deploy-web.sh`. [The shell README](../shell/README.md#dedicated-web-site)
describes the licence notices and what an upload retains from the previous release.
