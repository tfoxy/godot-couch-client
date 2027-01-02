# Code of your own in a fork

A fork can add its own code to both clients in files that this repository does not have, so that merging a new version
rarely conflicts there. These places are easy to find, but they may change in any version. Check this page after each
merge. They are compiled into your build.

Put your code in new files and keep changes to existing files small.

## Web client

Every `.ts` file directly in `web/src/extensions/` is called, on the Website and on the page that a host serves. Keep
helpers in a folder below it. For example, `web/src/extensions/clock.ts`:

```ts
import type { Extension } from '../extensions'

export default {
  start({ entry }) {
    entry.dataset.fork = 'my-fork'
  },
  view({ root }) {
    const clock = document.createElement('p')
    root.append(clock)
    const timer = setInterval(() => { clock.textContent = new Date().toLocaleTimeString() }, 1000)
    return () => clearInterval(timer)
  },
} satisfies Extension
```

- `start` runs once per page load. `entry` is the form for choosing a host or a player.
- `view` runs for each game view, while it is still hidden. `root` is a layer over the picture and is removed with the
  view. It lets touches and clicks through; an element that needs them sets `pointer-events: auto`. A large one can cover the
  buttons at the top of the screen.
- On an upright phone or tablet the layer is turned with the picture, so it stays wider than tall. Size what you draw by the
  layer, not by the window, and use `--safe-top`, `--safe-right`, `--safe-bottom` and `--safe-left` instead of the browser's insets.
- The function that `view` returns runs once, when that view goes away. After a reconnect or a change of the picture's shape,
  the next view is made before the old one goes.
- An error in these calls is logged and the client goes on. A file that throws while it loads stops the client.
- The deployment accepts an exact list of files. Put styles and images in the code, not in separate files.

## App

The app adds one instance of `shell/extensions/extension.gd` when it starts. It has to extend `Node`:

```gdscript
extends Node


func view_started(view: Control) -> void:
	var label := Label.new()
	label.text = "My fork"
	view.add_child(label)


func view_ended(_view: Control) -> void:
	pass
```

- `view_started` is called when a game's picture is made and `view_ended` just before it is freed, with the same `view`.
  Both are optional. Nodes added to `view` are freed with it.
- During a reconnect the old picture stays until the new one is there, so the next `view_started` can come before
  `view_ended` of the old one. A change of the connection within one view calls neither.
- When the app closes during a game, `view_ended` can come after your node has left the tree.
- A file that does not load or does not extend `Node` is logged and skipped. Godot cannot catch an error inside it.
