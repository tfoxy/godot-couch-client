# Shared host dialog

The host dialog in `host/ui/` works with Godot 4.1.1, 4.5.1 and 4.7.2. It takes values from the
consuming mod and emits commands for the mod to handle. All calls and signals run on the main thread.

## Mounting and lifetime

Build the resource pack from the repository root with
`python3 host/scripts/build-ui.py --out couch_host_ui.pck`. The output is a deterministic Godot
format-2 PCK containing the dialog's scripts, scene, PNG icons and text catalogues. Run the same
script with `--check couch_host_ui.pck` to verify that an existing pack matches the current sources. Use
`ProjectSettings.load_resource_pack(absolute_pack_path)` before loading the dialog scene.

The resource entry point is `res://couch_host_ui/dialog.tscn`. Mount the dialog under the Control
that defines the available area. Create one instance per opening, call `setup(options)` and the
initial `update(section, value)` calls, and then `open()`.

```gdscript
# After the resource pack has been mounted successfully:
var scene := load("res://couch_host_ui/dialog.tscn") as PackedScene
var dialog := scene.instantiate()
dialog.setup({"language": "en", "own_input": true})
parent.add_child(dialog)
dialog.command.connect(handle_host_command)
dialog.closed.connect(on_dialog_closed)
dialog.update("networks", {
    "chosen": "lan",
    "entries": [{"id": "lan", "kind": "ethernet", "title": "Ethernet",
        "line": "192.168.1.20", "recommended": true, "warning": ""}]
})
# Supply the other initial sections through update() as well.
dialog.open()
```

An unknown key is ignored. A wrong type is logged and leaves the old value. `update` replaces
one section. Values marked with an asterisk in the tables below come from the mod, already in
the player's language. Other visible text comes from the dialog's catalogue. The mod keeps its
Callables alive as long as the dialog needs them.

`close()` hides the dialog, emits the `closed` signal at once and ends its hold on input. It stays
in the tree, invisible, until the key or button that closed it is released, then frees itself.
It also frees itself at once when its parent is freed or the window loses focus. A new instance
may open while the old one waits. Each opening has its own state.

## Options

| Key | Value |
| --- | --- |
| `look` | Dictionary of colour roles (Godot `Color` or an HTML colour string), and optionally a `theme` (`Theme`) supplying fonts. Roles omitted use the defaults. |
| `language` | Language tag, default `en` |
| `game` | Game name* |
| `own_input` | Boolean, default `true` |
| `internet` | An option of the consuming mod, off by default. When false, entries of kind `internet` are dropped. |
| `make_button` | Optional Callable, described below |
| `show_tip` | Optional Callable, described below |
| `play_sound` | Optional Callable, described below |
| `report` | Callable taking a problem id and returning report text* |
| `help` | Extra help steps*, each with `title` and `text` |
| `solo` | Boolean, default `false`. Changes the title of the empty Players page. |
| `focus` | `rail` (default), or `way` to start on the way selector |

`make_button(role: String, text: String)` returns a `BaseButton`, which the dialog wires itself,
or a dictionary `{control, on_pressed, set_state}`. The `control` is a `Control`, `on_pressed` is
a Callable taking the dialog's handler (`Callable`), and `set_state` is a Callable taking
`{disabled: bool, busy: bool, text: String}`. Roles are `main`, `quiet`, `close` and `icon`. Either
form activates once per press by mouse, the game's own accept input and gamepad, never while disabled
or busy, and takes focus on the control.

`show_tip(owner: Control, title: String, text: String)` shows a tip beside the owner. The kit hides
it again when the pointer leaves the owner, focus moves away or the owner leaves the tree. When
the shown tip's text changes, the dialog calls the kit again with the new text. Empty text sends
no call, and the kit dismisses the tip when the pointer or focus leaves. The dialog supplies
built-in parts when the corresponding Callable is absent.

`play_sound(kind: String)` lets the game make its own sounds for the dialog's built-in buttons, rows
and switches: `hover` when the pointer or the focus reaches one, `press` when one is used. Buttons
from `make_button` that are a dictionary make their own.

## Sections

Each value is a dictionary except `notices`, which is an array. Ids and enum values are strings,
flags are booleans, and counts are integers. `since_s` is elapsed seconds and may be fractional.
Asterisks mark localized strings supplied by the mod. The JSON examples linked below have a
`section` and `value` member, so they can be passed directly through `update`.

| Section | Value |
| --- | --- |
| `networks` | `{chosen, entries: [{id, kind, title*, line*, recommended, warning*, tip*}]}`. Kinds are `ethernet`, `wifi`, `vpn`, `name`, `fixed`, `internet`, `other`. `warning` turns the line amber and shows as the tip. `tip` replaces the dialog's own words about that kind. The entry can still be chosen. |
| `ways` | `{chosen, entries: [{id, title*, icon, state, line*, enabled, reason*, setup: {text*} or null}]}`. States are `ready`, `preparing`, `setup`, `problem`, `off`. |
| `code` | `{rows, address, copy, message*, action: {id, text*} or null, title*, text*}`. `rows` is an array of strings of 0 and 1, without a border. The dialog adds four squares of border. With no rows, it shows the title, message or text and the action in place of the code. `copy` is the text to copy. |
| `players` | `{people: [{id, name*, icon, line*, warn, devices: [{id, label*, kind, line*, step, steps, since_s}]}], problems: [P], solved: [P], dropped, unreached}`. `icon` and device `kind` are `phone`, `tablet`, `pc`, `unknown`. An empty name shows “Choosing a name”. Set `warn` for trouble only. Without `since_s` a device shows no seconds. `unreached` says that no device has reached the host for a while: a quiet line below the join steps then points to the help. |
| `textures` | `{available, state, done, total, left, failed, phones: [{name*, kind}]}`. States are `none`, `running`, `cancelling`, `ready`, `partial`, `failed`. |
| `mods` | `{available, loaded, total, entries: [{id, name*, on, locked, line*}], ask: {text*, names*} or null, note*}`. `names` is an array of strings. |
| `couch_play` | `{available, mode, modes: [{id, title*, text*}]}`. |
| `notices` | `[{id, tone, title*, text*, actions: [{id, text*, main}]}]`. Tones are `info`, `warn`, `error`. Cards appear at the top of the first page. |

Ids of rows, problems, notices and actions must be nonempty and unique within their list.

Each problem `P` is `{id, title*, line*, tone, text*, advice*, outcome*, actions: [{id, text*, main, busy}], report, dismiss}`.
Problem tones are `warn` (waiting or limited, amber exclamation mark), `error` (failed, red X),
`ok` (recovered, green check), `ended` (over without being solved, muted square), and `info`
(neutral, muted exclamation mark). The tone determines the mark in both `problems` and `solved`.
The flags `report` and `dismiss` indicate the available report and dismissal actions.

Network and way selectors preserve the mod's chosen id. The second line shows the address or
other caption. The open list appends “recommended” for a recommended network and uses one flat
list, including disabled entries that can take focus and explain their reason. Closed selectors
ellipsize long names and captions and show the caption alone. The code is black on white, drawn at
whole pixels per square without filtering. The address below the code is shown in full. The links
move below it when they need more space, and a long address wraps. The code gives up height if
needed to fit these lines. After the mod handles the `copy` command it calls
`copied(ok: bool)` to display a green check or red feedback for 1.5 seconds.

### Players

The Players page shows current problems above people and folds solved problems into an Earlier
list. A problem opens automatically until the host chooses a row. Only one row is expanded at
once. Updates keep the selected row, focus and scroll position by id. A recovered problem keeps
its expanded state when the mod moves it to `solved`. Devices in an expanded player row show the
mod's stage, the supplied step counters, and elapsed seconds while a step is in progress. Elapsed
seconds advance locally from the last `players` snapshot while the row is visible.

Problem and notice action captions, details and outcomes are supplied by the mod. A busy problem
action cannot be activated, including when the state changes during a press. Dismissal and problem
actions affect the page when the mod sends a new snapshot. Technical details call `report(id)` to
read the selectable report and emit `copy_report` on request; the mod answers through `copied(ok)`.
Answers to `copy` and `copy_report` must arrive in the order of their requests. Each place
displays its own feedback for 1.5 seconds if the same address and copy text, or the same opening
of the report, is still shown. If the problem disappears or its `report` flag becomes false,
the report text stays open and the Copy report action is hidden until the report is available again.

### Textures, Mods, Couch play and help

Textures are shown when `textures.available` is true. The status, progress bar, counters and
phone list come from the latest snapshot. The `textures.phones` list contains phones and tablets
only. Other device kinds are ignored in the Players hint and the Textures benefits list. Preparation and cancellation emit requests. The mod owns
the job across dialog openings. The running state has a Cancel action, and the cancelling state
has progress without an action. Ready can be checked again. Failed textures can be retried. A
partial cache with no failed textures represents preparation still needed, including when the
total is unknown.

The Mods page shows one row per id. Locked mods that are on appear under Always on; mods that
are held off by a dependency stay in the other group. The rail shows `loaded/total` when
those counts differ. The introduction includes the supplied `note`, or the shared explanation
of when changes take effect. A short paragraph below the list explains removing mods and their
visuals and the author's claim about gameplay. Unlocked rows emit `toggle_mod`, and their switches
follow the next snapshot. Locked rows explain their supplied line. A non-null `ask` displays the supplied
question and names with Turn off all and Cancel. The answers emit `confirm_mods` or
`cancel_mods`; the mod clears the question in a new snapshot. Keyboard and gamepad focus
returns to the row that requested the change.

When `couch_play.available` is true, Couch play is the first rail page and Mods is hidden.
The mode rows show the supplied titles and descriptions. Selecting a row emits `set_couch_play`
with its id, and the selected mark follows the next snapshot. While the first mode is selected,
the mod supplies a `code` section with empty rows and an action to enable Couch play.

The help link opens five numbered steps in a subpage, followed by the extra steps supplied in
`options.help`. Back returns to the previous page and scroll position.

### Languages

Pass `language` to `setup` to select the dialogue's language. The supported tags are
`en`, `zh-Hans`, `de`, `es-419`, `es-ES`, `fr`, `it`, `ja`, `ko`, `pl`, `pt-BR`, `ru`, `th`
and `tr`. The dialogue matches the tag first, then its language, using English if unavailable.
Chinese uses Simplified Chinese for `zh`, `zh-CN`, `zh-SG` and explicit Simplified script tags.
Traditional Chinese falls back to English. A bare `es` uses Spain Spanish and Latin American
regional tags use `es-419`. A bare `pt` uses Brazilian Portuguese.

Changing the language with `setup` repaints the open dialogue and retains the host's data,
selected page, expanded row and focus. Supplied captions and report text are displayed verbatim.
The dialogue uses cardinal number forms for its selected language and ungrouped integer counts
with the Latin digits used by the supported locales.

The flat JSON catalogues are in `host/ui/texts/`. Named placeholders such as `{count}` keep the
same names in every language. Plural keys use CLDR suffixes such as `.one`, `.few`, `.many` and
`.other`. Each language includes the forms it needs and `.other`. Run
`python3 scripts/check-texts.py host/ui/texts` to check the files, and
`host/ui/tests/run.sh` to check the actual catalogue consumers and control sizes.

### Examples

| Section | Examples |
| --- | --- |
| Networks | [List](../host/ui/tests/examples/networks-list.json), [warning](../host/ui/tests/examples/networks-warning.json), [internet](../host/ui/tests/examples/networks-internet.json), [empty](../host/ui/tests/examples/networks-empty.json) |
| Ways | [Ready](../host/ui/tests/examples/ways-ready.json), [preparing](../host/ui/tests/examples/ways-preparing.json), [setup](../host/ui/tests/examples/ways-setup.json), [problem](../host/ui/tests/examples/ways-problem.json), [off](../host/ui/tests/examples/ways-off.json), [empty](../host/ui/tests/examples/ways-empty.json) |
| Code | [Ready](../host/ui/tests/examples/code-ready.json), [preparing](../host/ui/tests/examples/code-preparing.json), [setup](../host/ui/tests/examples/code-setup.json), [problem](../host/ui/tests/examples/code-problem.json), [off](../host/ui/tests/examples/code-off.json) |
| Players | [Empty](../host/ui/tests/examples/players-empty.json), [playing](../host/ui/tests/examples/players-playing.json), [problem](../host/ui/tests/examples/players-problem.json), [busy](../host/ui/tests/examples/players-busy.json), [solved](../host/ui/tests/examples/players-solved.json), [error](../host/ui/tests/examples/players-error.json) |
| Textures | [None](../host/ui/tests/examples/textures-none.json), [running](../host/ui/tests/examples/textures-running.json), [cancelling](../host/ui/tests/examples/textures-cancelling.json), [ready](../host/ui/tests/examples/textures-ready.json), [partial](../host/ui/tests/examples/textures-partial.json), [failed](../host/ui/tests/examples/textures-failed.json), [unavailable](../host/ui/tests/examples/textures-unavailable.json) |
| Mods | [All](../host/ui/tests/examples/mods-all.json), [partial](../host/ui/tests/examples/mods-partial.json), [ask](../host/ui/tests/examples/mods-ask.json), [unavailable](../host/ui/tests/examples/mods-unavailable.json) |
| Couch play | [Off](../host/ui/tests/examples/couch_play-off.json), [solo screens](../host/ui/tests/examples/couch_play-solo.json), [every screen](../host/ui/tests/examples/couch_play-all.json), [unavailable](../host/ui/tests/examples/couch_play-unavailable.json) |
| Notices | [Empty](../host/ui/tests/examples/notices-empty.json), [info](../host/ui/tests/examples/notices-info.json), [warn](../host/ui/tests/examples/notices-warn.json), [error](../host/ui/tests/examples/notices-error.json) |

## Commands

The `command(name: String, args: Dictionary)` signal carries the following commands. An empty
args dictionary is shown as `{}`.

| Name | Args | What the mod does |
| --- | --- | --- |
| `opened`, `closed` | `{}` | Manage its input guard and capture |
| `choose_network`, `choose_way`, `setup_way` | `{id}` | Send `networks`, `ways`, `code` |
| `code_action` | `{id}` | Handle the action whose id was supplied in `code` |
| `copy` | `{text}` | Answer with `copied(ok)` |
| `problem_action` | `{id, action}` | Handle the problem action, then send `players` |
| `dismiss`, `copy_report` | `{id}` | Dismiss the problem or copy its report. Answer `copy_report` with `copied(ok)`. |
| `prepare_textures`, `cancel_textures` | `{}` | Start or cancel preparation |
| `toggle_mod` | `{id}` | Send `mods`, perhaps with `ask` |
| `confirm_mods`, `cancel_mods` | `{}` | Answer the mods question |
| `set_couch_play` | `{id}` | Change screen access |
| `notice_action` | `{id, action}` | Handle the notice action |

## Input

Call `cancel()`, `accept()`, `next()`, `previous()`, `move(direction: Vector2)`, `scroll(pages: int)`,
`retake_focus()` and `set_pointer(bool)` to drive the dialog from the game's input system.
When `own_input` is true the dialog calls those methods from Godot's `ui_*` actions and gamepad
buttons and marks the events handled. When it is false the mod drives those methods itself.

Cancel closes the open list, then any sub page or question, then the dialog. One press of a key or
button closes one level, however many of the game's actions it is bound to. A click on the dimmed
cover closes the dialog or only the list if one is open. Clicks inside the frame never close the
whole dialog, except its close button. Vertical movement stays inside the rail, page or left side.
Right moves from the left side to the rail and from the rail to the page. Left goes back. Tab and
Shift+Tab walk all controls and wrap. While a list is open only its entries are reachable. Without
a pointer, focus starts on the chosen rail entry (or the way selector when requested). With a
pointer, nothing looks focused. A focused control that is rebuilt or becomes disabled hands focus
to its successor inside the dialog.

In both input modes the dialog watches presses in `_input` before the game's hotkey system sees
them. It remembers the last pressed key (physical key code) or button (device and number) still
down. If `cancel()`, `accept()` or a native button press closes it, it swallows the release of exactly
that input. Other releases pass through. Changed bindings work with the same mechanism.

## Look and size

The colour roles are `ground`, `surface`, `raised`, `text`, `muted`, `accent`, `on-accent`, `mark`,
`link`, `warn`, `warn-back`, `good`, `danger`, `focus`, `dim`. Override only those needed by the mod.
For example, `setup({"look": {"accent": Color("#b2dbc9")}})` changes the accent. A mod's tests can
call `preload("res://couch_host_ui/palette.gd").contrast_failures(look)` to obtain any text pairs
with contrast below 4.5:1, including their measured ratios.

`look.theme` supplies the fonts: its default font for text, and its `bold_font` of the type
`RichTextLabel` for titles, chosen entries and main buttons. Without that `bold_font` the dialog
thickens the default font. Calling `setup` again with another theme changes both.

The layout unit is `min(parent_height / 1080, parent_width / 1680)`. In units, the outer gutter is
24, the rail is 240 wide, and the right panel keeps a width of 840 to 1200. The code takes the height
remaining after selectors, address and spacing, subject to the panel's minimum width. A parent
resize lays the dialog out again and keeps its state. All lengths and font sizes use the unit,
and the Control scale remains one.

## Places

The functions in `places.gd` are easy to find and may change in any version. Each dialog has its
own `dialog.places` instance. Call its functions before `open()` with an id unique within that
kind of place, an order number and the content to show. Cards, rows and player rows share an id
space. Builders are Callables taking no arguments and returning fresh, unparented Controls. The
dialog owns those Controls and frees them with itself. Builders run at opening, and the same
Controls are kept across page switches and resizes. Use containers and the dialog's `unit` and
`colours` when building custom Controls. The rail is built from the pages'
`{id, title, icon, value, warn}` data. Built-in pages use orders 100 (Couch play), 200 (Players),
300 (Textures) and 400 (Mods), subject to their availability. Lower orders appear first, with
equal orders sorted by id. Call `retake_focus()` after disabling a registered Control. If the mod
leaves a disabled Control focused, the next accept repairs focus without activating its successor.

| Function | Content |
| --- | --- |
| `add_page(id, order, info, build)` | Rail metadata `{title, icon, value, warn}` and an optional content builder |
| `add_card(id, order, page_id, build)` | A hint card on a page |
| `add_row(id, order, page_id, build)` | A row on a page |
| `add_player_row(id, order, player_id, build)` | A row or action shown when that player is present |
| `add_way(id, order, value)` | A connection way using the same values as a `ways.entries` item |
| `add_network(id, order, value)` | A network entry using the same values as a `networks.entries` item |

The original selector entries have orders corresponding to their zero-based positions in the
section's `entries` array. New entries use the order supplied at registration. The mod handles
selection through the existing commands and updates the chosen id through the section as usual.
A section entry with the same id as a registered entry supplies its current values. Internet
entries obey the dialog's `internet` option.

For example, before opening:

```gdscript
var places = dialog.places
places.add_page("options", 250, {"title": "Options", "icon": "mods", "value": "", "warn": false},
    make_options_content)
places.add_card("hint", 10, "options", make_hint_card)
places.add_row("extra_option", 20, "options", make_option_row)
places.add_player_row("extra_action", 10, "player-id", make_player_action)
places.add_way("local", -1, {"title": "Local connection", "icon": "link",
    "state": "ready", "line": "Available", "enabled": true, "reason": "", "setup": null})
places.add_network("extra", -1, {"kind": "other", "title": "Extra adapter",
    "line": "gamebox.local", "recommended": false, "warning": ""})
```

Each `make_...` function in this example returns the Control for its place. The runnable example
in [ui.gd](../host/ui/tests/ui.gd) registers all six places and checks ordering, input, section
updates and ownership.
