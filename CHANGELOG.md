# Changelog

Release notes for Couch Client. Each tagged version has a `## [x.y.z] - YYYY-MM-DD` section, written
from the `Changelog:` trailers as `docs/commit-and-release.md` describes. A tag without a section
does not release.

## Unreleased

### Added
- The native client finds couch hosts on the local network and keeps saved hosts.
- The shell verifies signed format 2 manifests and checks pack paths before loading code.
- The shell asks before trusting a new pack publisher and refuses changed or revoked keys.
- Client packs use the shell-owned render-stream receiver through coreApi 1.
- The native client opens on a hosts screen and returns to it when a session ends.
- The native client manages cached packs, pack settings and trusted publishers.
- The native client reconnects to its host after returning from the background.
