# Changelog

Release notes for Couch Client. Each tagged version has a `## [x.y.z] - YYYY-MM-DD` section, written
from the `Changelog:` trailers as `docs/commit-and-release.md` describes. A tag without a section
does not release.

## Unreleased

## [0.1.0] - 2026-12-19

The first release of Couch Client, the native app for couch co-op sessions: an Android arm64 APK
that finds a host on the local network and plays through the pack the host serves.

### Added
- Finds couch hosts on the local network and keeps saved hosts.
- Opens on a hosts screen and returns to it when a session ends, saying why in plain words.
- Verifies signed format 2 pack manifests and checks pack paths before loading any pack code.
- Trusts the Couch Co-op publisher out of the box, asks before trusting any other pack publisher,
  and refuses changed or revoked publisher keys.
- Client packs use the app's render-stream receiver through coreApi 1.
- Manages cached packs, pack settings and trusted publishers, and asks before forgetting a
  publisher.
- Asks before leaving a session, in a prompt that is readable on phones.
- Reconnects to the host after returning from the background, and keeps the screen awake during a
  session.
- Installs as `io.github.tfoxy.couchclient`, named Couch Client.
- Licensed under Apache-2.0; builds ship the license and the Godot and native adapter notices.
