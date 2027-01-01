# godot-couch-client

The native and web clients connect to a selected HTTPS host and draw its 2D canvas through
[Scenewire](https://github.com/tfoxy/godot-scenewire). The [session client](docs/session.md)
supports live view, extra controls and an optional confined WebAssembly predictor. The player
chooses which features to use. A separate legacy shell runs signed client packs for older hosts.

See the [build instructions](shell/README.md) for local Android, Windows and dedicated web bundles.

A fork can keep its own code in [files of its own](docs/forks.md).

Status: pre-release. The first target is a sideloaded Android APK.

"Godot" is used to describe what the client works with. This project is not affiliated with or endorsed by
the Godot Foundation.

## License

Couch Client is released under the [Apache License, Version 2.0](LICENSE). Redistributions must keep the
[NOTICE](NOTICE) file.

Shell builds carry these files under `legal/`, together with Scenewire's `LICENSE` and `NOTICE`, the
Godot Engine's license and third-party notices, and the third-party licenses of the native receiver
adapter.
