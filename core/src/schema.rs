//! Settings validation. Numeric rules mirror the shell and Python
//! tool validators, including selectable slider ticks at very large offsets.
//! A session profile with a negotiated minor knows a few more words and leaves
//! out what uses a word it does not know, after checking it. Other formats refuse unknown words.

use serde_json::{Map, Value};
use std::collections::{BTreeMap, BTreeSet};

const COMMON_FIELDS: &[&str] = &["key", "type", "label", "default"];
const METADATA_FIELDS: &[&str] = &[
    "group",
    "impact",
    "scope",
    "applies",
    "platforms",
    "help",
    "visibleWhen",
];
// Only a profile with a negotiated minor knows it.
const DEVICE_DEFAULTS: &str = "deviceDefaults";
const GROUPS: &[&str] = &["performance", "display", "controls", "sound", "advanced"];
const PROFILE_GROUPS: &[&str] = &[
    "performance",
    "display",
    "readability",
    "controls",
    "sound",
    "advanced",
];
const SCOPES: &[&str] = &["device", "host"];
const PROFILE_SCOPES: &[&str] = &["device", "host", "seat"];
const APPLIES: &[&str] = &["live", "reconnect", "session"];
const IMPACTS: &[&str] = &["fps", "delay", "sharpness", "battery"];
const PLATFORMS: &[&str] = &["native", "web"];

const MAX_PRESETS: usize = 6;
const MAX_STEPS: f64 = 1000.0;
const STEP_TOLERANCE: f64 = 1e-9;
const RANGE_VALUE_RELATIVE_TOLERANCE: f64 = 8.881784197001252e-16;
const RANGE_VALUE_STEP_TOLERANCE: f64 = 0.001;

pub(crate) type Values = BTreeMap<String, Value>;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Format {
    Two,
    Three,
    /// Format 3 as a session profile with a negotiated minor reads it: a new
    /// word parses, and marks its setting as one to leave out. No input can
    /// name it, and [`prune_profile_settings`] runs before a session uses it.
    Profile,
}

impl Format {
    pub(crate) fn parse(value: &Value) -> Option<Self> {
        match value.as_f64()? {
            2.0 => Some(Self::Two),
            3.0 => Some(Self::Three),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Platform {
    Native,
    Web,
}

impl Platform {
    pub(crate) fn parse(text: &str) -> Option<Self> {
        match text {
            "native" => Some(Self::Native),
            "web" => Some(Self::Web),
            _ => None,
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum Activation {
    Live,
    Reconnect,
    Session,
}

struct Range {
    min: f64,
    max: f64,
    step: f64,
}

impl Range {
    fn parse(item: &Map<String, Value>) -> Option<Self> {
        let range = Self {
            min: number(item.get("min")?)?,
            max: number(item.get("max")?)?,
            step: number(item.get("step")?)?,
        };
        if range.min < range.max
            && range.step > 0.0
            && range.ticks(range.max) <= MAX_STEPS + STEP_TOLERANCE
        {
            Some(range)
        } else {
            None
        }
    }

    fn ticks(&self, value: f64) -> f64 {
        let offset = value - self.min;
        if offset.is_finite() {
            offset / self.step
        } else {
            value / self.step - self.min / self.step
        }
    }

    fn last_tick(&self) -> f64 {
        let ticks = self.ticks(self.max);
        let nearest = ticks.round();
        if (ticks - nearest).abs() <= STEP_TOLERANCE {
            nearest
        } else {
            ticks.floor()
        }
    }

    fn value_at(&self, tick: f64) -> f64 {
        let offset = tick * self.step;
        let value = if offset.is_finite() {
            self.min + offset
        } else {
            (tick + self.min / self.step) * self.step
        };
        value.clamp(self.min, self.max)
    }

    fn accepts(&self, value: f64) -> bool {
        if value < self.min || value > self.max {
            return false;
        }
        let ticks = self.ticks(value);
        let nearest = ticks.round();
        if !ticks.is_finite() || nearest < 0.0 || nearest > self.last_tick() {
            return false;
        }
        if (ticks - nearest).abs() <= STEP_TOLERANCE {
            return true;
        }
        // A large minimum can lose precision on subtraction. Compare against
        // the actual slider value at this tick, within the same bounded
        // tolerance as the settings validators.
        let magnitude = value.abs().max(self.min.abs());
        let tolerance = (magnitude * RANGE_VALUE_RELATIVE_TOLERANCE)
            .min(self.step * RANGE_VALUE_STEP_TOLERANCE);
        (value - self.value_at(nearest)).abs() <= tolerance
    }

    fn matches(&self, value: f64, expected: f64) -> bool {
        let last = self.last_tick();
        self.ticks(value).round().clamp(0.0, last) == self.ticks(expected).round().clamp(0.0, last)
    }
}

enum Kind {
    Bool,
    Enum(Vec<String>),
    Range(Range),
    /// A new type: what its values mean is not known.
    Unknown,
}

pub(crate) struct VisibilityRule {
    pub(crate) key: String,
    pub(crate) equals: Value,
}

pub(crate) struct Item {
    pub(crate) key: String,
    pub(crate) default: Value,
    pub(crate) host: bool,
    /// Scope `seat`: the setting is this player's own.
    pub(crate) seat: bool,
    /// `deviceDefaults.phone`: the default a phone starts from instead.
    pub(crate) phone: Option<Value>,
    pub(crate) activation: Activation,
    pub(crate) visible_when: Option<VisibilityRule>,
    /// The known ones; a new platform word is not listed.
    platforms: Vec<Platform>,
    kind: Kind,
    /// False if this setting, or one it depends on, uses a new word.
    known: bool,
}

impl Item {
    pub(crate) fn supports(&self, platform: Platform) -> bool {
        self.platforms.contains(&platform)
    }

    pub(crate) fn accepts(&self, value: &Value) -> bool {
        match &self.kind {
            Kind::Bool => value.is_boolean(),
            Kind::Enum(options) => value
                .as_str()
                .is_some_and(|value| options.iter().any(|option| option == value)),
            Kind::Range(range) => number(value).is_some_and(|value| range.accepts(value)),
            Kind::Unknown => true,
        }
    }

    pub(crate) fn matches(&self, value: &Value, expected: &Value) -> bool {
        if let Kind::Range(range) = &self.kind {
            if let (Some(value), Some(expected)) = (number(value), number(expected)) {
                return range.matches(value, expected);
            }
            return false;
        }
        value == expected
    }
}

pub(crate) struct Preset {
    pub(crate) id: String,
    pub(crate) values: Values,
}

fn number(value: &Value) -> Option<f64> {
    value.as_f64().filter(|value| value.is_finite())
}

fn short_string(value: &Value, max: usize) -> Option<&str> {
    let text = value.as_str()?;
    (1..=max).contains(&text.chars().count()).then_some(text)
}

fn key(value: &Value) -> Option<&str> {
    let text = value.as_str()?;
    let mut bytes = text.bytes();
    if text.len() > 32
        || !bytes.next()?.is_ascii_lowercase()
        || !bytes.all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'_')
    {
        return None;
    }
    Some(text)
}

fn options(value: &Value) -> Option<Vec<String>> {
    let entries = value.as_array()?;
    if !(1..=16).contains(&entries.len()) {
        return None;
    }
    let mut values = Vec::new();
    for entry in entries {
        let entry = entry.as_object()?;
        let value = short_string(entry.get("value")?, 32)?.to_owned();
        short_string(entry.get("label")?, 64)?;
        if entry.len() != 2 || values.contains(&value) {
            return None;
        }
        values.push(value);
    }
    Some(values)
}

/// Words from a fixed list. [`Format::Profile`] also takes new ones and
/// records that it met one.
struct Words {
    open: bool,
    met_new: bool,
}

impl Words {
    fn take(&mut self, word: &str, known: &[&str]) -> bool {
        let new = !known.contains(&word);
        self.met_new |= new;
        self.open || !new
    }

    fn choice<'a>(
        &mut self,
        item: &'a Map<String, Value>,
        field: &str,
        default: &'a str,
        known: &[&str],
    ) -> Option<&'a str> {
        let text = match item.get(field) {
            Some(value) => value.as_str()?,
            None => default,
        };
        self.take(text, known).then_some(text)
    }

    fn choices<'a>(&mut self, value: &'a Value, known: &[&str]) -> Option<Vec<&'a str>> {
        let values = value.as_array()?;
        // The limit counts new words too.
        if !(1..=known.len()).contains(&values.len()) {
            return None;
        }
        let mut seen = Vec::new();
        for value in values {
            let text = value.as_str()?;
            if !self.take(text, known) || seen.contains(&text) {
                return None;
            }
            seen.push(text);
        }
        Some(seen)
    }
}

fn visibility(value: &Value, seen: &[Item], platforms: &[Platform]) -> Option<VisibilityRule> {
    let rule = value.as_object()?;
    let depends_on = rule.get("key")?.as_str()?;
    let dependency = seen.iter().find(|item| item.key == depends_on)?;
    let equals = rule.get("equals")?;
    if rule.len() != 2
        || !dependency.accepts(equals)
        || !platforms
            .iter()
            .all(|platform| dependency.supports(*platform))
    {
        return None;
    }
    Some(VisibilityRule {
        key: depends_on.to_owned(),
        equals: equals.clone(),
    })
}

fn parse_item(value: &Value, format: Format, seen: &[Item]) -> Option<Item> {
    let item = value.as_object()?;
    let key = key(item.get("key")?)?;
    if seen.iter().any(|item| item.key == key) {
        return None;
    }
    short_string(item.get("label")?, 64)?;
    let default = item.get("default")?;
    let type_name = item.get("type")?.as_str()?;
    let fields = type_fields(type_name);
    let mut words = Words {
        open: format == Format::Profile,
        met_new: false,
    };
    let kind = match type_name {
        "bool" => Kind::Bool,
        "enum" => Kind::Enum(options(item.get("options")?)?),
        "range" => Kind::Range(Range::parse(item)?),
        _ if words.open => {
            words.met_new = true;
            Kind::Unknown
        }
        _ => return None,
    };
    if !item.keys().all(|field| {
        let field = field.as_str();
        COMMON_FIELDS.contains(&field)
            || fields.contains(&field)
            || (format != Format::Two && METADATA_FIELDS.contains(&field))
            || (words.open && field == DEVICE_DEFAULTS)
    }) {
        return None;
    }
    let (groups, scopes) = match format {
        Format::Profile => (PROFILE_GROUPS, PROFILE_SCOPES),
        Format::Two | Format::Three => (GROUPS, SCOPES),
    };
    words.choice(item, "group", "performance", groups)?;
    if let Some(impact) = item.get("impact") {
        words.choices(impact, IMPACTS)?;
    }
    if let Some(help) = item.get("help") {
        short_string(help, 200)?;
    }
    let scope = words.choice(item, "scope", "device", scopes)?;
    let (host, seat) = (scope == "host", scope == "seat");
    let applies = words.choice(item, "applies", "session", APPLIES)?;
    let activation = match applies {
        "live" => Activation::Live,
        "reconnect" => Activation::Reconnect,
        _ => Activation::Session,
    };
    let platforms = match item.get("platforms") {
        Some(value) => words
            .choices(value, PLATFORMS)?
            .into_iter()
            .filter_map(Platform::parse)
            .collect(),
        None => vec![Platform::Native, Platform::Web],
    };
    let visible_when = match item.get("visibleWhen") {
        Some(rule) => Some(visibility(rule, seen, &platforms)?),
        None => None,
    };
    // `visibility` found the parent among the settings already seen.
    let known = !words.met_new
        && visible_when
            .as_ref()
            .is_none_or(|rule| seen.iter().all(|item| item.key != rule.key || item.known));
    let mut phone = None;
    if let Some(defaults) = item.get(DEVICE_DEFAULTS) {
        phone = defaults.as_object()?.get("phone").cloned();
        // Only a known scope or timing refuses them: a new word leaves the
        // setting out, and where a new type may have them is not known.
        let refused =
            !seat && scopes.contains(&scope) || applies != "live" && APPLIES.contains(&applies);
        if refused && !matches!(kind, Kind::Unknown) {
            return None;
        }
    }
    let definition = Item {
        key: key.to_owned(),
        default: default.clone(),
        host,
        seat,
        phone,
        activation,
        platforms,
        visible_when,
        kind,
        known,
    };
    let fits = definition
        .phone
        .as_ref()
        .is_none_or(|v| definition.accepts(v));
    (fits && definition.accepts(default)).then_some(definition)
}

fn type_fields(type_name: &str) -> &'static [&'static str] {
    match type_name {
        "enum" => &["options"],
        "range" => &["min", "max", "step"],
        _ => &[],
    }
}

/// Drop every member of an object that is not named. Other values are left for
/// the strict checks to refuse.
pub(crate) fn retain_fields(value: &mut Value, fields: &[&str]) {
    if let Some(map) = value.as_object_mut() {
        map.retain(|field, _| fields.contains(&field.as_str()));
    }
}

/// Drop the fields a definition, its options and its visibility rule do not
/// have.
fn drop_setting_extras(value: &mut Value) {
    let type_name = value.get("type").and_then(Value::as_str);
    let fields = [
        COMMON_FIELDS,
        METADATA_FIELDS,
        type_fields(type_name.unwrap_or_default()),
        &[DEVICE_DEFAULTS],
    ]
    .concat();
    retain_fields(value, &fields);
    if let Some(defaults) = value.get_mut(DEVICE_DEFAULTS) {
        retain_fields(defaults, &["phone"]);
    }
    if let Some(options) = value.get_mut("options").and_then(Value::as_array_mut) {
        for option in options {
            retain_fields(option, &["value", "label"]);
        }
    }
    if let Some(rule) = value.get_mut("visibleWhen") {
        retain_fields(rule, &["key", "equals"]);
    }
}

/// Leave out what a minor-tolerant client does not know:
///
/// * fields a definition, option, visibility rule or preset does not have;
/// * settings with a new word, and those whose visibility depends on one;
/// * the preset values of those settings, and presets that empties.
///
/// Everything but the unknown fields is checked as sent, before anything is
/// left out, with the limits counting every entry. Only what a new type means
/// cannot be checked: its default, its dependents' `equals` and its preset
/// values need only be present.
pub(crate) fn prune_profile_settings(
    settings: &mut Value,
    presets: &mut Value,
) -> Result<(), &'static str> {
    if let Some(items) = settings.as_array_mut() {
        items.iter_mut().for_each(drop_setting_extras);
    }
    if let Some(entries) = presets.as_array_mut() {
        for preset in entries {
            retain_fields(preset, &["id", "label", "hint", "values"]);
        }
    }
    let items = parse_settings(settings, Format::Profile).ok_or("invalid_schema")?;
    parse_presets(presets, &items).ok_or("invalid_presets")?;
    let omitted: BTreeSet<&str> = items
        .iter()
        .filter(|item| !item.known)
        .map(|item| item.key.as_str())
        .collect();
    if let Some(items) = settings.as_array_mut() {
        items.retain(|item| {
            !item["key"]
                .as_str()
                .is_some_and(|name| omitted.contains(name))
        });
    }
    if let Some(entries) = presets.as_array_mut() {
        entries.retain_mut(|preset| {
            let values = preset.get_mut("values").and_then(Value::as_object_mut);
            values.is_none_or(|values| {
                values.retain(|name, _| !omitted.contains(name.as_str()));
                !values.is_empty()
            })
        });
    }
    Ok(())
}

pub(crate) fn parse_settings(schema: &Value, format: Format) -> Option<Vec<Item>> {
    let items = schema.as_array()?;
    let limit = if format == Format::Two { 32 } else { 64 };
    if items.len() > limit {
        return None;
    }
    let mut seen = Vec::with_capacity(items.len());
    for item in items {
        seen.push(parse_item(item, format, &seen)?);
    }
    Some(seen)
}

pub(crate) fn parse_presets(presets: &Value, items: &[Item]) -> Option<Vec<Preset>> {
    let presets = presets.as_array()?;
    if presets.len() > MAX_PRESETS {
        return None;
    }
    let mut seen: Vec<Preset> = Vec::with_capacity(presets.len());
    for preset in presets {
        let preset = preset.as_object()?;
        let id = key(preset.get("id")?)?;
        if preset.len() != if preset.contains_key("hint") { 4 } else { 3 }
            || seen.iter().any(|preset| preset.id == id)
        {
            return None;
        }
        short_string(preset.get("label")?, 24)?;
        if let Some(hint) = preset.get("hint") {
            short_string(hint, 32)?;
        }
        let values = preset.get("values")?.as_object()?;
        if !(1..=64).contains(&values.len()) {
            return None;
        }
        for (key, value) in values {
            let item = items.iter().find(|item| &item.key == key)?;
            if !item.accepts(value) {
                return None;
            }
        }
        seen.push(Preset {
            id: id.to_owned(),
            values: values.iter().map(|(k, v)| (k.clone(), v.clone())).collect(),
        });
    }
    Some(seen)
}
