//! Pack-format settings validation. Numeric rules mirror the shell and signing
//! tool validators, including selectable slider ticks at very large offsets.

use serde_json::{Map, Value};
use std::collections::BTreeMap;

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
const GROUPS: &[&str] = &["performance", "display", "controls", "sound", "advanced"];
const IMPACTS: &[&str] = &["fps", "delay", "sharpness", "battery"];
const PLATFORMS: &[&str] = &["native", "web"];

const MAX_STEPS: f64 = 1000.0;
const STEP_TOLERANCE: f64 = 1e-9;
const RANGE_VALUE_RELATIVE_TOLERANCE: f64 = 8.881784197001252e-16;
const RANGE_VALUE_STEP_TOLERANCE: f64 = 0.001;

pub(crate) type Values = BTreeMap<String, Value>;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum Format {
    Two,
    Three,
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
        // tolerance as the pack-format validators.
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
}

pub(crate) struct VisibilityRule {
    pub(crate) key: String,
    pub(crate) equals: Value,
}

pub(crate) struct Item {
    pub(crate) key: String,
    pub(crate) default: Value,
    pub(crate) host: bool,
    pub(crate) activation: Activation,
    pub(crate) visible_when: Option<VisibilityRule>,
    platforms: Vec<Platform>,
    kind: Kind,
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

fn choice<'a>(
    item: &'a Map<String, Value>,
    field: &str,
    default: &'a str,
    allowed: &[&str],
) -> Option<&'a str> {
    let text = match item.get(field) {
        Some(value) => value.as_str()?,
        None => default,
    };
    allowed.contains(&text).then_some(text)
}

fn choices<'a>(value: &'a Value, allowed: &[&str]) -> Option<Vec<&'a str>> {
    let values = value.as_array()?;
    if !(1..=allowed.len()).contains(&values.len()) {
        return None;
    }
    let mut seen = Vec::new();
    for value in values {
        let text = value.as_str()?;
        if !allowed.contains(&text) || seen.contains(&text) {
            return None;
        }
        seen.push(text);
    }
    Some(seen)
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
    let (kind, fields): (Kind, &[&str]) = match item.get("type")?.as_str()? {
        "bool" => (Kind::Bool, &[]),
        "enum" => (Kind::Enum(options(item.get("options")?)?), &["options"]),
        "range" => (Kind::Range(Range::parse(item)?), &["min", "max", "step"]),
        _ => return None,
    };
    if !item.keys().all(|field| {
        let field = field.as_str();
        COMMON_FIELDS.contains(&field)
            || fields.contains(&field)
            || (format == Format::Three && METADATA_FIELDS.contains(&field))
    }) {
        return None;
    }
    choice(item, "group", "performance", GROUPS)?;
    if let Some(impact) = item.get("impact") {
        choices(impact, IMPACTS)?;
    }
    if let Some(help) = item.get("help") {
        short_string(help, 200)?;
    }
    let host = choice(item, "scope", "device", &["device", "host"])? == "host";
    let activation = match choice(
        item,
        "applies",
        "session",
        &["live", "reconnect", "session"],
    )? {
        "live" => Activation::Live,
        "reconnect" => Activation::Reconnect,
        _ => Activation::Session,
    };
    let platforms = match item.get("platforms") {
        Some(value) => choices(value, PLATFORMS)?
            .into_iter()
            .map(Platform::parse)
            .collect::<Option<Vec<_>>>()?,
        None => vec![Platform::Native, Platform::Web],
    };
    let visible_when = match item.get("visibleWhen") {
        Some(rule) => Some(visibility(rule, seen, &platforms)?),
        None => None,
    };
    let definition = Item {
        key: key.to_owned(),
        default: default.clone(),
        host,
        activation,
        platforms,
        visible_when,
        kind,
    };
    definition.accepts(default).then_some(definition)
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
    if presets.len() > 6 {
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
