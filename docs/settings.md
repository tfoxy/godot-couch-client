# Session settings and presets

The settings array allows up to 32 definitions in format 2 and 64 in format 3.

In format 2, every item is an object with exactly the common fields and any additional fields
for its type. Format 3 also allows the metadata fields below.

| Field | Value |
| --- | --- |
| `key` | A unique string matching `^[a-z][a-z0-9_]{0,31}$`. |
| `type` | `bool`, `enum` or `range`. |
| `label` | A display string of 1–64 characters. |
| `default` | A valid value of the declared type. |

- A `bool` has a JSON boolean value and no additional fields.
- An `enum` adds `options`, an array of 1–16 objects with exactly `value` and `label`.
  Each `value` is a unique string of 1–32 characters and each `label` is a string of 1–64
  characters. The default is one of the option values.
- A `range` adds the finite numbers `min`, `max` and `step`. Its minimum is less than its
  maximum, its step is positive, and `(max - min) / step` is at most 1000. Values are numbers
  within the bounds at whole steps from `min`. Decimal step comparisons allow for floating-point rounding
  up to 0.001 of a step, within the bounds and the selectable tick range.

### Format 3 settings and presets

Format 3 allows up to 64 settings. Each definition retains the common and per-type fields
above, and may include any of the following metadata. Other fields are refused.

| Field | Value | Default when absent |
| --- | --- | --- |
| `group` | `performance`, `display`, `controls`, `sound` or `advanced`. | `performance` |
| `impact` | An array of 1–4 unique values from `fps`, `delay`, `sharpness`, `battery`. | No impact tags |
| `scope` | `device` or `host` (affects every player on the host). | `device` |
| `applies` | `live`, `reconnect` or `session`. | `session` |
| `platforms` | An array of 1–2 unique values from `native`, `web`. | Both platforms |
| `help` | A display string of 1–200 characters. | No help text |
| `visibleWhen` | An object with exactly `key` and `equals`. | Always visible |

`visibleWhen.key` must refer to an earlier definition in the settings array, and `equals`
must be a valid value for that definition. The referenced definition's effective platforms
must include every platform of the dependent definition. An item is visible only if its
referenced item is visible and its resolved value equals `equals`. The rule applies
transitively through earlier definitions. Range values match at the same selectable step
to account for floating-point rounding. Group expansion in a client does not change the condition.

A format-3 profile requires a `presets` array of at most six objects. Each has exactly
`id`, `label` and `values`, with an optional `hint`.

| Field | Value |
| --- | --- |
| `id` | A unique string matching `^[a-z][a-z0-9_]{0,31}$`. |
| `label` | A display string of 1–24 characters. |
| `hint` | When present, a display string of 1–32 characters. |
| `values` | An object with 1–64 entries. Every key must name a declared setting, and every value must be valid for it. |

Help text, preset labels and hints use the same single-line sanitization as setting labels.
The shared core resolves values for the current platform. Invalid saved values fall back to
the declared defaults. Visibility affects the displayed controls independently of value resolution.
A preset applies only its supported settings. Clients may display presets that have no applicable
settings on the current platform. Group ordering and expansion are presentation choices.

## Session profiles

A session profile with a negotiated minor also accepts the `readability` group and the
`seat` scope. Seat settings affect the player's seat and require no host confirmation.
A live seat setting may have `deviceDefaults` with a valid `phone` value, used on phones
when no valid stored choice exists. See [profile schema 1](session.md#profile-schema-1)
for the additional constraints and handling of newer fields. A profile without a
minor uses the format-3 rules above.
