use crate::schema::{
    parse_presets, parse_settings, Activation, Format, Item, Platform, Preset, Values,
};
use crate::{required, CoreResult};
use serde_json::{json, Map, Value};
use std::collections::BTreeSet;

pub(crate) struct SettingsSession {
    items: Vec<Item>,
    presets: Vec<Preset>,
    platform: Platform,
    saved: Values,
    effective: Values,
    reconnect: Values,
    session: Values,
    /// The host's list of settings that do nothing in the game now.
    unavailable: Vec<Value>,
    /// The player's own values that the host has yet to report while they are
    /// available. Each is sent at most once, and a change drops it.
    wishes: Values,
    /// The wishes the player picked again. Nothing was sent for that, so the
    /// first report, also with a `chosen`, was written without knowing of it.
    early: BTreeSet<String>,
}

impl SettingsSession {
    pub(crate) fn start(input: &Map<String, Value>) -> Result<Self, &'static str> {
        let format = Format::parse(required(input, "format")?).ok_or("invalid_input")?;
        Self::start_as(format, input, false)
    }

    /// Start under a format the caller chose rather than one the input names.
    pub(crate) fn start_as(
        format: Format,
        input: &Map<String, Value>,
        phone: bool,
    ) -> Result<Self, &'static str> {
        let platform = required(input, "platform")?
            .as_str()
            .and_then(Platform::parse)
            .ok_or("invalid_input")?;
        let items = parse_settings(required(input, "settings")?, format).ok_or("invalid_schema")?;
        let presets = match format {
            Format::Two => match input.get("presets") {
                None => Vec::new(),
                Some(value) if value.as_array().is_some_and(Vec::is_empty) => Vec::new(),
                _ => return Err("invalid_presets"),
            },
            Format::Three | Format::Profile => {
                parse_presets(required(input, "presets")?, &items).ok_or("invalid_presets")?
            }
        };
        let stored = required(input, "saved")?.as_object();
        let mut wishes = Values::new();
        let saved: Values = items
            .iter()
            .filter(|item| item.supports(platform))
            .map(|item| {
                let own = stored
                    .and_then(|stored| stored.get(&item.key))
                    .filter(|value| item.accepts(value))
                    .or(item.phone.as_ref().filter(|_| phone));
                if let Some(own) = own {
                    if item.seat && matches!(item.activation, Activation::Live) {
                        wishes.insert(item.key.clone(), own.clone());
                    }
                }
                (item.key.clone(), own.unwrap_or(&item.default).clone())
            })
            .collect();
        Ok(Self {
            items,
            presets,
            platform,
            effective: saved.clone(),
            saved,
            reconnect: Values::new(),
            session: Values::new(),
            unavailable: Vec::new(),
            wishes,
            early: BTreeSet::new(),
        })
    }

    pub(crate) fn resolved(&self) -> Value {
        json!({
            "ok": true,
            "saved": self.saved,
            "visible_keys": self.visible_keys(),
            "preset_ids": self.preset_ids(),
        })
    }

    pub(crate) fn state(&self) -> Value {
        json!({
            "ok": true,
            "saved": self.saved,
            "effective": self.effective,
            "reconnect": self.reconnect,
            "session": self.session,
            "visible_keys": self.visible_keys(),
            "preset_ids": self.preset_ids(),
        })
    }

    pub(crate) fn call(&mut self, method: &str, input: &Map<String, Value>) -> CoreResult {
        match method {
            "settings_state" => Ok(self.state()),
            "change" => {
                let patch = required(input, "patch")?
                    .as_object()
                    .ok_or("invalid_input")?;
                self.change(patch, host_confirmation(input)?)
            }
            "apply_preset" | "apply_health_fix" => {
                let id = required(input, "id")?.as_str().ok_or("invalid_input")?;
                let confirm_host = host_confirmation(input)?;
                if method == "apply_health_fix" && self.health_fix_ids(&[id.to_owned()]).is_empty()
                {
                    return Ok(json!({"ok": false, "error": "fix_not_eligible"}));
                }
                self.apply_preset(id, confirm_host)
            }
            "begin_reconnect" => Ok(self.begin_reconnect()),
            "host_settings" => self.host_settings(input),
            _ => Err("unknown_method"),
        }
    }

    fn item(&self, key: &str) -> Option<&Item> {
        self.items.iter().find(|item| item.key == key)
    }

    fn available(&self, key: &str) -> bool {
        !self
            .unavailable
            .iter()
            .any(|unavailable| unavailable == key)
    }

    /// Take the host's record. Its values win, except that the first report of
    /// an available setting the player has a wish for is answered with it.
    /// Joining a screen in use drops all wishes. A value that the record calls
    /// `chosen` is the player's own, and wins.
    fn host_settings(&mut self, input: &Map<String, Value>) -> CoreResult {
        let values = required(input, "values")?
            .as_object()
            .ok_or("invalid_input")?;
        let strings = |name: &str| match input.get(name) {
            None => Ok(None),
            Some(list) => list
                .as_array()
                .filter(|list| list.iter().all(Value::is_string))
                .map(Some)
                .ok_or("invalid_input"),
        };
        let chosen = strings("chosen")?;
        let in_use = match input.get("inUse") {
            Some(value) => value.as_bool().ok_or("invalid_input")?,
            None => false,
        };
        if let Some(list) = strings("unavailable")? {
            self.unavailable = list.clone();
        }
        if in_use {
            self.wishes.clear();
        }
        let mut send = Values::new();
        let mut accepted = Values::new();
        for item in &self.items {
            let Some(mut value) = values.get(&item.key).filter(|value| {
                (item.host || item.seat) && item.supports(self.platform) && item.accepts(value)
            }) else {
                continue;
            };
            let available = self.available(&item.key);
            let (wish, early) = if available {
                (self.wishes.remove(&item.key), self.early.remove(&item.key))
            } else {
                (None, false)
            };
            if item.seat
                && matches!(item.activation, Activation::Live)
                && available
                && !early
                && chosen.is_some_and(|list| list.iter().any(|k| *k == item.key))
            {
                accepted.insert(item.key.clone(), value.clone());
            } else if let Some(wish) = &wish {
                if !item.matches(wish, value) {
                    send.insert(item.key.clone(), wish.clone());
                    value = wish;
                }
            }
            self.saved.insert(item.key.clone(), value.clone());
            self.effective.insert(item.key.clone(), value.clone());
            self.reconnect.remove(&item.key);
            self.session.remove(&item.key);
        }
        let mut reply = json!({"ok": true, "send": send, "state": self.state()});
        if chosen.is_some() {
            reply["chosen"] = json!(accepted);
        }
        Ok(reply)
    }

    /// Visibility follows manifest order; each declared dependency has
    /// already been evaluated when its dependent setting is visited.
    fn visible_keys(&self) -> Vec<&str> {
        let mut visible = Vec::new();
        for item in self
            .items
            .iter()
            .filter(|item| item.supports(self.platform) && self.available(&item.key))
        {
            let shown = match &item.visible_when {
                Some(rule) => {
                    visible.contains(&rule.key.as_str())
                        && self
                            .item(&rule.key)
                            .zip(self.saved.get(&rule.key))
                            .is_some_and(|(dependency, value)| {
                                dependency.matches(value, &rule.equals)
                            })
                }
                None => true,
            };
            if shown {
                visible.push(item.key.as_str());
            }
        }
        visible
    }

    fn preset_values<'a>(
        &'a self,
        preset: &'a Preset,
    ) -> impl Iterator<Item = (&'a Item, &'a Value)> {
        self.items
            .iter()
            .filter(|item| item.supports(self.platform) && self.available(&item.key))
            .filter_map(|item| preset.values.get(&item.key).map(|value| (item, value)))
    }

    fn preset_ids(&self) -> Vec<&str> {
        self.presets
            .iter()
            .filter(|preset| {
                let mut values = self.preset_values(preset).peekable();
                values.peek().is_some()
                    && values.all(|(item, expected)| {
                        self.saved
                            .get(&item.key)
                            .is_some_and(|value| item.matches(value, expected))
                    })
            })
            .map(|preset| preset.id.as_str())
            .collect()
    }

    pub(crate) fn health_fix_ids(&self, ids: &[String]) -> Vec<String> {
        let visible = self.visible_keys();
        let mut fixes = Vec::new();
        for id in ids {
            let Some(preset) = self.presets.iter().find(|preset| &preset.id == id) else {
                continue;
            };
            let has_visible_key = self
                .preset_values(preset)
                .any(|(item, _)| visible.contains(&item.key.as_str()));
            let changes_effective = self.preset_values(preset).any(|(item, expected)| {
                self.effective
                    .get(&item.key)
                    .is_some_and(|value| !item.matches(value, expected))
            });
            if has_visible_key && changes_effective && !fixes.contains(id) {
                fixes.push(id.clone());
            }
        }
        fixes
    }

    fn apply_preset(&mut self, id: &str, confirm_host: bool) -> CoreResult {
        let preset = self
            .presets
            .iter()
            .find(|preset| preset.id == id)
            .ok_or("unknown_preset")?;
        let patch = self
            .preset_values(preset)
            .map(|(item, value)| (item.key.clone(), value.clone()))
            .collect();
        self.change(&patch, confirm_host)
    }

    fn change(&mut self, patch: &Map<String, Value>, confirm_host: bool) -> CoreResult {
        for (key, value) in patch {
            let item = self.item(key).ok_or("unknown_key")?;
            if !item.supports(self.platform) {
                return Err("unsupported_platform");
            }
            if !self.available(key) {
                return Err("unavailable");
            }
            if !item.accepts(value) {
                return Err("invalid_value");
            }
        }
        if !confirm_host {
            let keys: Vec<_> = self
                .items
                .iter()
                .filter(|item| item.host && patch.contains_key(&item.key))
                .map(|item| &item.key)
                .collect();
            if !keys.is_empty() {
                return Ok(json!({
                    "ok": false,
                    "needs_host_confirm": true,
                    "keys": keys,
                }));
            }
        }

        let mut live = Values::new();
        for item in &self.items {
            let Some(value) = patch.get(&item.key) else {
                continue;
            };
            // A value that changes nothing and is the wish does not drop it.
            let is = |held: &Values| held.get(&item.key).is_some_and(|v| item.matches(value, v));
            if !(is(&self.saved) && is(&self.wishes)) {
                self.wishes.remove(&item.key);
            }
            if self.wishes.contains_key(&item.key) {
                self.early.insert(item.key.clone());
            } else {
                self.early.remove(&item.key);
            }
            self.saved.insert(item.key.clone(), value.clone());
            let matches_effective = self
                .effective
                .get(&item.key)
                .is_some_and(|effective| item.matches(value, effective));
            match item.activation {
                Activation::Live => {
                    if !matches_effective {
                        self.effective.insert(item.key.clone(), value.clone());
                        live.insert(item.key.clone(), value.clone());
                    }
                }
                Activation::Reconnect => {
                    update_pending(&mut self.reconnect, &item.key, value, matches_effective);
                }
                Activation::Session => {
                    update_pending(&mut self.session, &item.key, value, matches_effective);
                }
            }
        }
        Ok(json!({
            "ok": true,
            "live": live,
            "reconnect": self.reconnect,
            "session": self.session,
        }))
    }

    fn begin_reconnect(&mut self) -> Value {
        let reconnect = std::mem::take(&mut self.reconnect);
        self.effective.extend(reconnect.clone());
        json!({"ok": true, "reconnect": reconnect})
    }
}

fn host_confirmation(input: &Map<String, Value>) -> Result<bool, &'static str> {
    required(input, "confirm_host")?
        .as_bool()
        .ok_or("invalid_input")
}

fn update_pending(pending: &mut Values, key: &str, value: &Value, matches_effective: bool) {
    if matches_effective {
        pending.remove(key);
    } else {
        pending.insert(key.to_owned(), value.clone());
    }
}
