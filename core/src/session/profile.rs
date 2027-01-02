//! A data profile has its own handle and lifetime, independent of control and metrics.
use super::{
    distinct_ids, drop_extras as drop_record_extras, exact,
    gesture::{Gestures, HostGestures},
    id, is_plain,
    movement::Movement,
    number, plain, wire, Extensions, Object,
};
use crate::{
    required,
    schema::{prune_profile_settings, retain_fields, Format},
    settings::SettingsSession,
    CoreResult,
};
use serde_json::{json, Value};
use std::collections::BTreeSet;

pub(crate) struct Profile {
    view: u32,
    definitions: Value,
    choices: Option<Value>,
    revision: u32,
    received: u32,
    now: u32,
    movement: Movement,
    gestures: Gestures,
    tolerant: bool,
}

fn allowed(s: &str) -> bool {
    is_plain(s, 256) && !s.contains(['/', '\\']) && !s.starts_with("..")
}

// `names` also checks member names, which matters only where unknown members
// are ignored instead of refused.
fn text(v: &Value, names: bool) -> bool {
    match v {
        Value::String(s) => allowed(s),
        Value::Array(a) => a.iter().all(|v| text(v, names)),
        Value::Object(m) => m
            .iter()
            .all(|(name, v)| (!names || allowed(name)) && text(v, names)),
        _ => true,
    }
}

// Fields of the profile's own records that a later minor added. Settings and
// presets have their own pass.
fn drop_extras(v: &mut Value) {
    retain_fields(
        v,
        &[
            "schema", "settings", "presets", "actions", "seats", "gestures",
        ],
    );
    for (key, fields) in [
        ("actions", &["id", "label", "kind"][..]),
        ("seats", &["id", "label"][..]),
    ] {
        if let Some(entries) = v.get_mut(key).and_then(Value::as_array_mut) {
            for entry in entries {
                retain_fields(entry, fields);
            }
        }
    }
    if let Some(flags) = v.get_mut("gestures") {
        retain_fields(flags, &["peek", "drag", "scroll"]);
    }
}

fn definitions(raw: &str, tolerant: bool) -> Option<Value> {
    let mut v = wire::parse_bounded(raw, 65536)?;
    // Text rules cover what is about to be left out as well.
    text(&v, tolerant).then_some(())?;
    if tolerant {
        drop_extras(&mut v);
    }
    exact(
        &v,
        &[
            "schema", "settings", "presets", "actions", "seats", "gestures",
        ],
    )?;
    (number(&v["schema"])? == 1).then_some(())?;
    for key in ["actions", "seats"] {
        let list = v[key].as_array()?;
        (list.len() <= 32).then_some(())?;
        let mut seen = BTreeSet::new();
        for entry in list {
            if key == "actions" {
                exact(entry, &["id", "label", "kind"])?;
                matches!(entry["kind"].as_str()?, "trigger" | "confirm").then_some(())?;
            } else {
                exact(entry, &["id", "label"])?;
            }
            seen.insert(id(&entry["id"])?).then_some(())?;
            plain(&entry["label"], 256)?;
        }
    }
    let flags = &v["gestures"];
    exact(flags, &["peek", "drag", "scroll"])?;
    for key in ["peek", "drag", "scroll"] {
        flags[key].as_bool()?;
    }
    Some(v)
}

pub(crate) fn start(args: &Object) -> Result<(Profile, SettingsSession, Value), &'static str> {
    let view = number(required(args, "viewGeneration")?)
        .filter(|v| *v > 0)
        .ok_or("invalid_input")?;
    let raw = required(args, "text")?.as_str().ok_or("invalid_input")?;
    // Absent for a host without one; then nothing is tolerated.
    let tolerant = match args.get("minor") {
        Some(v) => {
            number(v).filter(|n| *n > 0).ok_or("invalid_input")?;
            true
        }
        None => false,
    };
    let phone = match args.get("device") {
        Some(v) => match v.as_str() {
            Some("phone") => true,
            Some("computer") => false,
            _ => return Err("invalid_input"),
        },
        None => false,
    };
    let mut v = definitions(raw, tolerant).ok_or("invalid_profile")?;
    let format = if tolerant {
        let mut settings = v["settings"].take();
        let mut presets = v["presets"].take();
        prune_profile_settings(&mut settings, &mut presets)?;
        v["settings"] = settings;
        v["presets"] = presets;
        Format::Profile
    } else {
        Format::Three
    };
    let input = json!({"settings":v["settings"],"presets":v["presets"],
        "platform":required(args,"platform")?,"saved":required(args,"saved")?});
    let settings = SettingsSession::start_as(format, input.as_object().unwrap(), phone)?;
    let reply = json!({"ok":true,"profile":v,"state":settings.state()});
    let mut movement = Movement::default();
    if tolerant {
        movement.enable_tolerance();
    }
    if let Some(enabled) = args.get("dragContinuity") {
        if enabled.as_bool().ok_or("invalid_input")? {
            movement.enable_drag_continuity();
        }
    }
    let profile = Profile {
        view,
        definitions: v,
        choices: None,
        revision: 0,
        received: 0,
        now: 0,
        movement,
        gestures: Gestures::default(),
        tolerant,
    };
    Ok((profile, settings, reply))
}

// Shape validation remains available after a downgrade, even after the
// separate profile handle and its choices have been disposed.
pub(super) fn choice_revision(view: u32, v: &Value) -> Option<u32> {
    exact(
        v,
        &["type", "viewGeneration", "revision", "actions", "seats"],
    )?;
    (v["type"] == "choices" && number(&v["viewGeneration"])? == view).then_some(())?;
    for key in ["actions", "seats"] {
        distinct_ids(&v[key], 32)?;
    }
    number(&v["revision"]).filter(|n| *n > 0)
}

impl Profile {
    /// The host's record. Its values go to the settings; its `gestures` stay
    /// here, for the gesture service. A refused call changes neither.
    pub(crate) fn host_settings(
        &mut self,
        settings: &mut SettingsSession,
        args: &Object,
    ) -> CoreResult {
        let gestures = match args.get("gestures") {
            Some(v) => Some(HostGestures::parse(v).ok_or("invalid_input")?),
            None => None,
        };
        let reply = settings.call("host_settings", args)?;
        if let Some(gestures) = gestures {
            self.gestures.set_host(gestures);
        }
        Ok(reply)
    }

    fn choices(&mut self, now: u32, v: Value) -> Option<()> {
        let revision = choice_revision(self.view, &v).filter(|n| *n > self.revision)?;
        for key in ["actions", "seats"] {
            for value in v[key].as_array()? {
                self.definitions[key]
                    .as_array()?
                    .iter()
                    .find(|e| e["id"] == *value)?;
            }
        }
        self.revision = revision;
        self.received = now;
        self.choices = Some(v);
        Some(())
    }

    fn route(&mut self, raw: &str, now: u32) -> Value {
        // Leave classification failures to the strict control decoder. In
        // particular a duplicate type must never turn a denial into an update.
        let Some(mut record) = wire::parse_bounded(raw, 32768) else {
            return json!({"ok":true, "route":"control"});
        };
        if self.tolerant {
            drop_record_extras(&mut record, Extensions::default());
        }
        match record["type"].as_str() {
            Some("choices") => {
                if raw.len() <= wire::MAX_BYTES && self.choices(now, record).is_some() {
                    return json!({"ok":true,"route":"choices","choices":self.choices,
                         "expiresMs":now.saturating_add(500)});
                }
            }
            Some("objects") => {
                // Choices and control records between two of these change nothing here.
                self.gestures.forget_record();
                if let Some((frame, sequence)) = self.movement.candidate(self.view, &record) {
                    if let Some(reply) = self.gestures.queue(now, frame, sequence, raw, &record) {
                        return reply;
                    }
                }
            }
            _ => return json!({"ok":true, "route":"control"}),
        }
        json!({"ok":true,"route":"ignored"})
    }

    pub(crate) fn call(&mut self, method: &str, args: &Object) -> CoreResult {
        if number(required(args, "viewGeneration")?) != Some(self.view) {
            return Err("stale_generation");
        }
        let now = number(required(args, "nowMs")?)
            .filter(|n| *n >= self.now)
            .ok_or("invalid_input")?;
        let raw = || required(args, "text")?.as_str().ok_or("invalid_input");
        let result = match method {
            "profile_route" => self.route(raw()?, now),
            "profile_same" => {
                let route = self.gestures.queue_same(now, args, &self.movement);
                if route == "full" {
                    return Ok(json!({"ok":true,"route":route}));
                }
                json!({"ok":true,"route":route})
            }
            "gesture_same" => {
                if !self.gestures.sync_same(args, now, &mut self.movement) {
                    return Ok(json!({"ok":true,"taken":false}));
                }
                if now - self.received >= 500 {
                    self.choices = None;
                }
                json!({"ok":true,"taken":true})
            }
            "gesture_sync" | "gesture_event" => {
                let event = args.get("event");
                if now - self.received >= 500
                    || event.is_some_and(|e| e["type"] == "cancel" && e["reason"] == "accessLost")
                {
                    self.choices = None;
                }
                let deadline = self
                    .choices
                    .as_ref()
                    .map(|_| self.received.saturating_add(500));
                self.gestures.call(
                    method,
                    args,
                    self.view,
                    now,
                    &self.definitions["gestures"],
                    &mut self.movement,
                    deadline,
                )?
            }
            "profile_choices" => {
                let mut record = wire::parse(raw()?).ok_or("invalid_choices")?;
                if self.tolerant {
                    drop_record_extras(&mut record, Extensions::default());
                }
                self.choices(now, record).ok_or("invalid_choices")?;
                json!({"ok":true,"choices":self.choices})
            }
            "profile_select" => {
                let kind = required(args, "kind")?.as_str().ok_or("invalid_input")?;
                let key = match kind {
                    "action" => "actions",
                    "seat" => "seats",
                    _ => return Err("invalid_input"),
                };
                let choice = id(required(args, "id")?).ok_or("invalid_input")?;
                let revision = number(required(args, "revision")?).ok_or("invalid_input")?;
                let v = self
                    .choices
                    .as_ref()
                    .filter(|_| now - self.received < 500 && self.revision == revision)
                    .ok_or("stale_choice")?;
                if !v[key].as_array().unwrap().iter().any(|item| item == choice) {
                    return Err("unavailable_choice");
                }
                json!({"ok":true,"selection":{"kind":kind,"id":choice,"revision":revision}})
            }
            "profile_clear" => {
                self.choices = None;
                self.gestures.reset();
                self.movement.clear()
            }
            "movement_update" => {
                // A direct update is for the applied picture alone.
                let frame = number(required(args, "appliedFrame")?).ok_or("invalid_input")?;
                let full = wire::parse_bounded(raw()?, 32768).ok_or("invalid_snapshot")?;
                let updated = self.movement.update(self.view, now, full, frame, args)?;
                self.gestures.forget_record();
                updated
            }
            "movement_check" => {
                let checked = self.movement.check(now, args)?;
                self.gestures.forget_record();
                checked
            }
            _ => return Err("unknown_method"),
        };
        self.now = now;
        Ok(result)
    }
}
