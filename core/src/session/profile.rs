//! A data profile has its own handle and lifetime, independent of control and metrics.
use super::{exact, id, movement::Movement, number, plain, wire, Object};
use crate::{required, settings::SettingsSession, CoreResult};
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
}

fn text(v: &Value) -> Option<()> {
    match v {
        Value::String(_) => {
            let s = plain(v, 256)?;
            if s.contains(['/', '\\']) || s.starts_with("..") {
                return None;
            }
        }
        Value::Array(a) => {
            for v in a {
                text(v)?;
            }
        }
        Value::Object(m) => {
            for v in m.values() {
                text(v)?;
            }
        }
        _ => {}
    }
    Some(())
}

fn definitions(raw: &str) -> Option<Value> {
    let v = wire::parse_bounded(raw, 65536)?;
    exact(
        &v,
        &[
            "schema", "settings", "presets", "actions", "seats", "gestures",
        ],
    )?;
    (number(&v["schema"])? == 1).then_some(())?;
    text(&v)?;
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
    let v = definitions(raw).ok_or("invalid_profile")?;
    let input = json!({"format":3,"settings":v["settings"],"presets":v["presets"],
        "platform":required(args,"platform")?,"saved":required(args,"saved")?});
    let settings = SettingsSession::start(input.as_object().unwrap())?;
    let reply = json!({"ok":true,"profile":v,"state":settings.state()});
    let profile = Profile {
        view,
        definitions: v,
        choices: None,
        revision: 0,
        received: 0,
        now: 0,
        movement: Movement::default(),
    };
    Ok((profile, settings, reply))
}

impl Profile {
    fn choices(&self, raw: &str) -> Option<Value> {
        let v = wire::parse(raw)?;
        exact(
            &v,
            &["type", "viewGeneration", "revision", "actions", "seats"],
        )?;
        (v["type"] == "choices"
            && number(&v["viewGeneration"])? == self.view
            && number(&v["revision"])? > self.revision)
            .then_some(())?;
        for key in ["actions", "seats"] {
            let mut seen = BTreeSet::new();
            for value in v[key].as_array()? {
                seen.insert(id(value)?).then_some(())?;
                self.definitions[key]
                    .as_array()?
                    .iter()
                    .find(|e| e["id"] == *value)?;
            }
        }
        Some(v)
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
            "profile_choices" => {
                let v = self.choices(raw()?).ok_or("invalid_choices")?;
                self.revision = number(&v["revision"]).unwrap();
                self.received = now;
                self.choices = Some(v);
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
                self.movement.clear()
            }
            "movement_update" => self.movement.update(self.view, now, raw()?, args)?,
            _ => self.movement.check(now, args)?,
        };
        self.now = now;
        Ok(result)
    }
}
