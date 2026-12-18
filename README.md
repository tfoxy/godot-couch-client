# godot-couch-client

A native couch co-op client for Godot games. The app is a generic shell: it finds a host on the local
network, downloads the host's signed client pack (GDScript, scenes and assets, never native code), verifies
it, and runs it. The pack drives the shell's render-stream view, which draws the host's 2D canvas through
[Scenewire](https://github.com/tfoxy/godot-scenewire)'s native receiver and sends input back.

Status: pre-release. The first target is a sideloaded Android APK.

"Godot" is used to describe what the client works with. This project is not affiliated with or endorsed by
the Godot Foundation.

## License

Couch Client is released under the [Apache License, Version 2.0](LICENSE). Redistributions must keep the
[NOTICE](NOTICE) file.

Shell builds carry these files under `legal/`, together with Scenewire's `LICENSE` and `NOTICE`, the
Godot Engine's license and third-party notices, and the third-party licenses of the native receiver
adapter.
