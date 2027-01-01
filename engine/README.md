# The app's own Godot build

Release builds of the Android app run on Godot 4.8 with the changes in `patches/`. Everything else in its export template is the official
release: `build-android-template.sh` replaces only the arm64 engine library. Windows keeps the official template.

| Patch | What it changes |
|---|---|
| `0001-compile-gles3-shaders-in-the-background.patch` | With OpenGL ES, canvas shaders with code and particle shaders compile on a second thread and context. Item programs take priority, so uncached particle programs wait for a gap in item requests. Cached particle programs can load during that wait. The picture goes on; what needs an unfinished shader is left out until it is ready, and particles then join where they would be. A long particle pre-process is spread over frames in the same way: only its last lifetime is drawn, and the emitter is shown when it is done. Off unless `rendering/gl_compatibility/background_shader_compilation/enabled` is set. |

```bash
engine/build-android-template.sh                    # prints the template's path; needs Android NDK 29.0.14206865
engine/test-engine.sh                               # builds a small Linux engine and tests the patches
scripts/build-android-shell.sh                      # exports with it; COUCHCLIENT_ENGINE=official takes the official one
```

The release workflow builds it in a job of its own and keeps the
template in the workflow cache. A debug build uses the official debug template.

Known limits, all only for an emitter that waited or that starts with a long pre-process:

- unless the render thread is waiting for it, a particle program absent from the cache starts compiling only after
  500 ms have passed since both its own request and the last item program request. There is no upper limit on the wait.
  Programs from the cache can load during it.
- it can be missing from a viewport that is drawn once or never cleared;
- its particles start where the emitter is when it is shown, not along the way it moved before;
- state that its shader keeps from one start of a particle to the next is lost, and a particle that its shader never ends
  is gone after one lifetime;
- a one-shot that ended and was started again before its shader was ready shows only `restart()`, not `emitting = true`.

`background_shader_compilation/log` prints one line for each program. `test_delay_msec` makes the worker slow, for tests.

To change a patch, edit a copy of the official source with the patches applied, and write the difference back as `git diff`
would. A Godot update needs new pins in `lib/source.sh` and the patches applied to the new source.
