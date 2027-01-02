# AGENTS.md

## Purpose

godot-couch-client holds the client apps for couch co-op: a generic native Godot shell and a web client. They find
hosts, join a host's session and show its picture through Scenewire's receivers. The repo owns both clients, the shared
client core (`core/`), the session contract, the host library for couch mods (`host/`), and the app's builds and releases.
It holds no game concepts: what is particular to a game reaches the clients as data from the host, for example in the
session profile.

## Godot references

The app runs on Godot 4.8: use `../godot-4.8-stable` for engine implementation and `../godot-docs-4.8` for
documentation. The games that host players bring their own engine, such as 4.5.1. For the host library in `host/`
and for what a game sends, use `../godot-4.5.1-stable` and `../godot-docs-4.5`.

## Architecture rules

- The shell is generic. Never add a game, product or STS2 concept to it.
- A host sends no code to the clients, except the optional predictor: confined WebAssembly without imports, checked by size
  and digest (`docs/session.md`).
- The receiver core (rs-core, capi, GDExtension, receiver GDScript) stays in `../godot-scenewire`. The shell stages
  it at build time from `COUCHCLIENT_SCENEWIRE_ROOT` (default `../godot-scenewire`) and never patches it.
- Treat `docs/session.md` and `docs/settings.md` as contracts with the hosts. Change them deliberately, with their vectors in
  `docs/vectors/`.

## Tooling

Use mise-managed tools from the repo root: `mise exec -- godot --version`. Heavy builds queue through
`scripts/heavy.sh`. Rendered checks run headless or in a private headless gamescope session, never on the
user's desktop.

- Run `scripts/install-agent-config.sh` after cloning and in every new worktree.
- Run `scripts/create-worktree.sh <name>` from the main checkout to create a configured worktree.
- Run `scripts/test.sh` for the tooling self-tests.
- See [shell/README.md](shell/README.md) for shell build and check commands.

## Commits

Follow `docs/commit-and-release.md`: Conventional Commits, one commit per coherent change on `main`. Push branches
or tags only on explicit request.

## Public and private material

This repository is public. Internal notes, plans, handoffs, device specifics and internal agent configuration live
in the private companion `tfoxy/godot-couch-client-internal`, checked out at `private/`. Source comments state the
contract and the reason, never private references.

@private/AGENTS.md
