# Design system

The web client and the native client share one set of colours, sizes and icons, and follow the rules below.
Screens that predate these values keep their own until they are rebuilt.

## Values

| Source | Holds |
|---|---|
| `design/tokens.json` | `color` and `size` |
| `design/icons.json` | icon names and their path data on a 24x24 box |

`scripts/generate-design.py` writes the outputs, which are committed:

| Output | Read by | Names |
|---|---|---|
| `web/src/tokens.css` | web client | `--color-<name>`, `--size-<name>` |
| `web/src/icons.ts` | web client | `icons['<name>']`, typed as `IconName` |
| `shell/ui/theme.tres` | native client | theme type `Couch` |
| `shell/ui/icons/<name>.svg` | native client | white 80x80 line drawings, coloured by the theme |

A size unit is a CSS pixel on the web and a canvas unit in Godot. In CSS, text sizes are in `rem` (units / 16),
other lengths in `px` and percentages in `%`. Godot theme names use `_` where the source has `-`, and theme
constants are whole numbers: a percentage drops its sign (`sheet` is 78), and a size with a decimal is stored in
tenths (`icon_stroke_tenths` is 18). A size that a theme style is built from (`text-*`, `space-1` to `space-4`,
`radius-mark`, `-s` and `-m`, `focus`, `hairline`, `icon`, `slider-track`, `slider-thumb`) must be a whole number.

### Colours

| Role | Value | Use |
|---|---|---|
| `ground`, `surface`, `raised` | `#0c171e`, `#14222a`, `#20343d` | page and rail; panel; selected row and buttons |
| `line`, `edge` | `#33474f`, `#75898f` | dividers (decorative); borders of controls |
| `text`, `muted` | `#edf4f3`, `#b0c2c5` | labels; help and units |
| `accent`, `on-accent` | `#9ce1c7`, `#0b2219` | on, focus and the main button; text on an accent fill |
| `selected` | `#264a3f` | current category, selected text |
| `all-seats`, `all-seats-back` | `#ffd08a`, `#46381f` | the "All seats" mark and the scan screen's warning |
| `danger`, `danger-back` | `#ffb0a7`, `#4a2726` | leaving, errors |
| `warn` | `#ffd394` | a metric or a health heading that is slow but not failing |
| `dim` | `#00000099` | the background behind a dialog |
| `on-game`, `on-game-shadow` | `#ffffff`, `#000000` | icons of buttons drawn over the game, and their shadow |

Text reaches a contrast of at least 4.5 on every background it is used on (the lowest pair is 6.6), and control
edges at least 3 (the lowest is 3.5). `scripts/test-design.py` checks these pairs.

### Sizes

| Size | Names | Units |
|---|---|---|
| Text | `text-s`, `-m`, `-l`, `-xl` | 12 help and stats, 14 rows, 16 inputs, 20 page title. Never smaller than 12 |
| Space | `space-1`, `-2`, `-3`, `-4`, `-6` | 4, 8, 12, 16, 24 |
| Row and touch target | `row`, `touch` | 44 at least. Rows grow with long labels and large text |
| Bar | `bar` | 32 |
| Icons | `icon`, `icon-small`, `icon-stroke` | 20 and 16 across, lines 1.8 on the 24x24 box |
| Corners | `radius-mark`, `-s`, `-m`, `-l` | 4 marks, 6 controls, 10 dialogs, 16 portrait sheet |
| Lines | `focus`, `hairline` | 2, 1 |
| Rail | `rail`, `rail-narrow` | 128, 52 |
| Panel | `panel`, `panel-min`, `panel-share`, `sheet` | 66% of the width, at least 480 and at most 580; 78% of the height as a sheet |
| Help strip | `help-share` | at most 30% of the panel's height, then it scrolls |
| Game button | `game-button` | 120 wide at least; the session page puts as many in a line as fit |
| Slider | `slider`, `slider-track`, `slider-thumb` | 132, 4, 20 |
| Switch | `switch-width`, `switch-height`, `switch-knob` | 42, 24, 15 |
| Dialog | `dialog` | 360 |
| Health card | `health-card` | 460 wide at most |
| Hosts | `host-row`, `hosts-width` | 52, 1040 |

Icons are line drawings. A control that shows only an icon always has a name for screen readers. The theme shows
button icons `icon` units wide.

## Components

A native screen opts in by setting the theme on its root control; the project sets no theme of its own. It gives
every control at least the `touch` height.

| Component | Godot type or variation | Look |
|---|---|---|
| Label, muted small label | `Label`, `CouchMutedLabel` | `text` at 14; `muted` at 12 |
| Heading, title | `CouchHeading`, `CouchTitle` | `accent` at 12; `text` at 20 |
| Button | `Button` | raised, with an edge |
| Main button, one per screen | `CouchMainButton` | accent fill |
| Danger button | `CouchDangerButton` | danger outline |
| Rail button | `CouchRailButton` | current: `selected` fill, accent text |
| Tab button | `CouchTabButton` | current: raised fill, accent underline |
| Segment, for two or three short choices | `CouchSegment` | current: accent fill |
| Text field | `LineEdit` | surface, with an edge |
| Slider, with its number beside it | `HSlider` | accent filled part and thumb |
| Slider that cannot be used, and its number | `CouchDisabledSlider`, `CouchDisabledValue` | muted filled part, thumb and number |
| Scroll bar | `HScrollBar`, `VScrollBar` | edge-coloured handle |
| Scrolling area that takes focus | `ScrollContainer` | the accent line around it |
| Panel | `Panel`, `PanelContainer` | surface |
| Selected row | `CouchRow` | raised |
| Help strip | `CouchHelpStrip` | ground, with a line above |
| Dialog | `CouchDialog` | raised, with an edge |
| All seats mark | `CouchAllSeatsMark` | `all-seats` on `all-seats-back` |
| Banner | `CouchBanner` | `danger` on `danger-back`, at 12 |
| Help strip text | `CouchHelpText` (`RichTextLabel`) | `muted` at 12; its first part takes the kind's colour |
| Row that is not selected | `CouchListRow` | a divider below, with the selected row's padding |
| Rail | `CouchRail` | `ground` |
| Sheet | `CouchSheet` | surface, round `radius-l` top corners |
| Switch with its label | `CheckButton` | label left, switch right, no box: the knob shows the state; focus: the accent line. `shell/ui/switch_drawing.gd` draws the switch |
| Stepper arrow and close button | `CouchArrowButton` | an `accent` icon with no box; disabled: muted |

Rail, tab and segment buttons are toggle buttons: the pressed state marks the current choice.

### States

Every control has these states:

- **Normal.** Hover looks the same, because a touch screen keeps a control hovered after a tap.
- **Pressed:** a raised fill or an accent mark, as the table above gives for the current choice.
- **Focus:** a 2-unit accent line inside the control. The main button uses a dark line inside its accent edge, and
  the slider marks its thumb.
- **Disabled:** muted and still readable.

A disabled segment, rail or tab button must still show which choice is current, by another mark such as a check or
a text value: Godot has no style for a control that is both disabled and pressed.

A segment's outline and fill are drawn 4 units inside its touch height at the top and bottom.

### Other components

The theme has no style for these; screens build them from the values.

- **Row:** label on the left, control on the right. Tapping the label selects the row and shows its help. When the
  text is too large, the control moves below the label.
- **Switch:** the state shows by the knob's side and the fill, not by colour alone.
- **Stepper:** for longer lists of choices. It stops at the ends.
- **Banner:** one line above the list, for errors, lost access and a shared screen.
- **Stats:** one line, measured only while visible.

A slider applies its value on release, and left and right keys move it one step. A dialog names the setting and its
old and new values, and Cancel has the first focus.

## Who a setting affects

The host declares its settings as data and the client draws them. A category appears when it has settings. The
client tells the player who a change reaches:

| Kind | Scope | Mark on the row | Help strip starts with | Asks first |
|---|---|---|---|---|
| This device | `device` | none | This device | no |
| This seat | `seat` | none | This seat | no |
| All seats | `host` | "All seats" mark | All seats | yes |

These are display rules. A [setting](settings.md) has the scope `device` or `host`. A session profile with a
negotiated [session minor](session.md#session-minor) may also use `seat`.

While the host reports that the player's settings also change a screen that others look at, the panel says so
above the list. A row keeps the name of its kind.

A help strip appears once per panel. A preset row describes the focused preset, or else those shown as current (the
widest of their kinds and the latest of their effects), and says nothing while it shows Custom and no preset has focus.
An unavailable setting counts for none of these, nor for whether a viewer may apply the preset.

## Layout

- Wide screens: the panel is on the right, clear of the display cutout.
- Tall screens: a sheet covers 78% of the height, and the game picture moves up so that it stays visible.
- On Hosts and player selection, label the field **Player name**. Leave `space-2` from the field to
  the visible **Join automatically next time** switch or checkbox, then `space-4` to **Join** or at least
  `space-4` to **Saved hosts** (`space-6` on the web). Keep the full tap area by extending it farther below the switch
  than above it, without overlapping the field or the next control.
- Start player selection at the top of the safe area. Put **Unencrypted local connection** `space-2`
  to the right of **Choose a player**, before Settings. Let the warning wrap in its own column
  and grow the header only when the text needs more room.
- Place **Cancel** `space-4` below **Join**. If there are players, put **Players** in the
  **Saved hosts** heading style at least `space-6` below **Cancel**. Leave `space-4` between rows.
  Without a name form, put **Cancel** below the last player with twice the row gap, followed by
  the automatic join option. Keyboard and gamepad focus follow the visible order.
- The web client uses the same settings panel before and during play. Before play, keep the category rail or tabs
  for **Display** and **Controls**, show **Close** and omit live readings and host controls. The help line reads
  “This device. Takes effect next session.”
- During play, settings that fit on one page share it, under headings. Categories are for longer lists.
- The one-page decision counts every shown row, group heading and the installation card at the list's width, against the height left by the
  header, help strip, banner and, on tall screens, tabs and Resume.
- On Apple touch devices without browser fullscreen, suggest installation at the start of **Display** when
  the page is hosted or a secure session is running. Hide the card in standalone or fullscreen display mode.
  The card uses `selected` with an `accent` border and a main button that wraps below the text on narrow panels.
  Its button opens the scrollable steps dialog with numbered steps and bold browser labels. The card has no
  setting row or help line. Close the steps with Escape or gamepad B and return focus to the card's button.
- A group that does not fit the list gets its own page, even when it is the only group.
- When a size change removes the tab that has focus, the current page's tab takes it.
- Game buttons, seat and Leave are never mixed with settings.
- Gamepad: shoulder buttons change category, up and down change row, left and right change the value.
- On the app's Hosts screen, the name and saved hosts sit beside the address form when two columns
  fit on a wide screen, and above it otherwise. Nearby hosts follow the form.
- On the web, **Hosts** centres the address form on the first visit. With a saved name or host, the name and
  automatic join option sit above **Saved hosts**. On wide screens this column scrolls independently to the left
  of the address form. When only one column fits, the form follows the saved hosts and the page scrolls as a whole.
- **Choose a player** replaces the web host page. The heading, warning, name form, player rows and **Cancel**
  scroll together. Keep the unencrypted connection warning between the title and **Settings**. Wrap it within
  that space on a narrow screen. Keyboard and gamepad focus follow the visible order.
- On both pages, align the left edge of the **Join automatically next time** checkbox with the name field.
- During [reconnection](session.md#the-way-back), keep the last picture in place. Once dimmed, show the message
  on a `surface` background above **Leave** so text in the picture cannot obscure it.
- After a failed web check, show the cause below the form, then the two addresses in two columns with the differing
  number bold in `warn`, then what to do, as a list when there is more than one check, and **Copy report**.
  **Connect** reads **Try again**. **Open the game's page** is the main button where the browser blocks the host.
- Sideways game: a phone or tablet browser that stays upright draws the game turned by a quarter, the picture's top at the page's
  right edge, from the first picture until the game is left. No iPhone browser can lock the screen to landscape. Everything over the
  game turns with it; the host list, the joining steps and the player list stay upright.
- Scan screen: the camera picture covers the screen in every orientation, with one line above a square outline and
  Cancel below; a code counts anywhere in the picture. With no picture to show (camera refused or failed), the
  message and its buttons stand together in the middle. The web client's scanner is laid out the same way. There,
  **Scan QR code** is the main button on **Hosts** when a camera is available.
- Scan warning: a code that is not a join link, or whose name is not found, raises a panel over the middle of the
  outline: the `warning` icon, what happened at `text-xl` and what to do at `text-l`, in `all-seats` on
  `all-seats-back`, with one short vibration. The outline takes the same colour. It stays 3 s (5 s for a name), and
  the same code brings it back only after 2 s out of view.

## Changing a value

1. Edit `design/tokens.json` or `design/icons.json`. Do not edit the outputs.
2. Run `python3 scripts/generate-design.py`. It removes the drawing of an icon that left the source, and reports any
   other file in `shell/ui/icons/` that it did not write.
3. Run `python3 scripts/test-design.py` and `scripts/test-session-boundary.sh`. The first fails if an output differs
   from its source or a colour pair is too faint; the second loads the theme and the icons in Godot.
4. Update the tables above if they name the value.
5. Commit the sources and the outputs together.
