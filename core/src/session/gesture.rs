//! The profile owns a single handoff between host snapshots, applied receiver
//! evidence and local input. Neither network arrival nor redraw advances a picture.
mod outcomes;
mod pointer;

use super::{
    exact, id,
    movement::{geometry, object, Movement},
    number,
    wire::LIMIT,
    Object,
};
use crate::{required, CoreResult};
use outcomes::Outcomes;
use pointer::Pointers;
use serde_json::{json, Value};
use std::collections::VecDeque;

type Point = [f64; 2];

fn point(value: &Value) -> Option<Point> {
    geometry::<2>(value)?;
    Some([value[0].as_f64()?, value[1].as_f64()?])
}

#[derive(Default)]
pub(super) struct Gestures {
    pending: Option<Waiting>,
    // A queued but later discarded record must not be replayed after a reset.
    highest: u32,
    arrivals: VecDeque<u32>,
    picture: Option<(u32, u32)>,
    expires: Option<u32>,
    objects: Vec<Value>,
    bindings: Vec<Value>,
    published: Vec<Value>,
    pointers: Pointers,
    outcomes: Outcomes,
}

struct Waiting {
    text: String,
    frame: u32,
    received: u32,
    ids: Vec<Value>,
}

fn ids(objects: &[Value]) -> Vec<Value> {
    objects.iter().map(|o| o["instanceId"].clone()).collect()
}

impl Gestures {
    pub(super) fn queue(
        &mut self,
        now: u32,
        frame: u32,
        sequence: u32,
        raw: &str,
        record: &Value,
    ) -> Option<Value> {
        if sequence <= self.highest || self.pending.as_ref().is_some_and(|w| frame < w.frame) {
            return None;
        }
        self.arrivals.retain(|t| now - t < 1000);
        if self.arrivals.len() == 60 {
            return None;
        }
        let ids = ids(record["objects"].as_array()?);
        self.arrivals.push_back(now);
        self.highest = sequence;
        let reply = json!({"ok":true,"route":"objects","frame":frame,"ids":ids,
            "expiresMs":now.saturating_add(500)});
        self.pending = Some(Waiting {
            frame,
            received: now,
            text: raw.to_owned(),
            ids,
        });
        Some(reply)
    }

    fn clear(&mut self, movement: &mut Movement, effects: &mut Vec<Value>) {
        self.pointers.cancel(&mut self.outcomes, effects);
        self.pending = None;
        self.expires = None;
        self.objects.clear();
        self.bindings.clear();
        movement.clear();
        if !self.published.is_empty() {
            self.published.clear();
            effects.push(json!({"type":"clear"}));
        }
    }

    fn expire(&mut self, now: u32, movement: &mut Movement, effects: &mut Vec<Value>) {
        if self.expires.is_some_and(|t| now >= t) {
            self.clear(movement, effects);
        } else if self
            .pending
            .as_ref()
            .is_some_and(|w| now - w.received >= 500)
        {
            self.pending = None;
        }
    }

    // The receiver reflows the retained hierarchy between grants. Use its
    // displayed poses for subsequent commands while retaining the grant's age.
    fn reflow(&mut self, poses: &Value) -> Option<()> {
        let poses = poses.as_array()?;
        if poses.len() != self.bindings.len() {
            return None;
        }
        for (binding, item) in self.bindings.iter().zip(&mut self.objects) {
            let row = poses
                .iter()
                .find(|row| row["instanceId"] == binding["instanceId"])?;
            if row["root"] != binding["root"]
                || number(&row["itemGeneration"]) != number(&binding["itemGeneration"])
            {
                return None;
            }
            // Godot reserializes integer components with a decimal part.
            // Compare effective geometry so equal transforms don't redraw.
            let pose = geometry::<6>(&row["pose"])?;
            if pose != geometry::<6>(&item["pose"])? {
                item["pose"] = row["pose"].clone();
                object(item)?;
            }
        }
        Some(())
    }

    fn sync(
        &mut self,
        args: &Object,
        view: u32,
        now: u32,
        movement: &mut Movement,
        effects: &mut Vec<Value>,
    ) -> Result<(), &'static str> {
        let picture = required(args, "picture")?;
        if picture.is_null() || picture.as_object().is_some_and(|m| m.is_empty()) {
            // Objects may arrive before the very first applied picture.
            if self.picture.take().is_some() {
                self.clear(movement, effects);
            }
            self.expire(now, movement, effects);
            return Ok(());
        }
        exact(picture, &["frame", "sequence"]).ok_or("invalid_input")?;
        let frame = number(&picture["frame"])
            .filter(|f| *f < u32::MAX)
            .ok_or("invalid_input")?;
        let seq = number(&picture["sequence"]).ok_or("invalid_input")?;
        if self
            .picture
            .is_some_and(|(f, s)| frame < f || seq < s || (seq == s && frame != f))
        {
            return Err("stale_frame");
        }
        let changed = self.picture != Some((frame, seq));
        self.picture = Some((frame, seq));
        let prior = json!({"appliedFrame":frame,"roots":required(args,"priorRoots")?});
        let checked = movement.check(now, prior.as_object().unwrap())?;
        if checked["cancel"] == true
            || (changed
                && !self.objects.is_empty()
                && self.reflow(required(args, "priorPoses")?).is_none())
        {
            self.clear(movement, effects);
            return Ok(());
        }
        self.expire(now, movement, effects);
        if self.pending.as_ref().is_some_and(|w| w.frame <= frame) {
            let pending = self.pending.take().unwrap();
            if pending.frame == frame {
                let next = json!({"appliedFrame":frame, "receivedMs":pending.received,
                    "roots":required(args,"nextRoots")?});
                // A rejected candidate cannot overwrite or prolong the old grant.
                if let Ok(mut accepted) =
                    movement.update(view, now, &pending.text, next.as_object().unwrap())
                {
                    let objects = std::mem::take(accepted["objects"].as_array_mut().unwrap());
                    if accepted["cancel"] == true || !self.pointers.eligible(&objects) {
                        self.pointers.cancel(&mut self.outcomes, effects);
                    }
                    self.expires =
                        (!objects.is_empty()).then_some(pending.received.saturating_add(500));
                    self.objects = objects;
                    self.bindings = std::mem::take(accepted["bindings"].as_array_mut().unwrap());
                }
            }
        }
        if changed {
            self.outcomes.picture(frame, seq);
        }
        Ok(())
    }

    // Each row is absolute. A granted child receives the same translation
    // as the granted ancestor only once, independently of its local rotation.
    fn rows(&self) -> Option<Vec<Value>> {
        let motion = self.pointers.motion(&self.objects);
        let mut rows = Vec::with_capacity(self.objects.len());
        for (object, binding) in self.objects.iter().zip(&self.bindings) {
            let mut drawn = object["pose"].clone();
            let mut raised = false;
            if let Some((target, shift)) = motion {
                let mut node = object;
                loop {
                    if node["handle"] == target["handle"] {
                        drawn[4] = json!(drawn[4].as_f64()? + shift[0]);
                        drawn[5] = json!(drawn[5].as_f64()? + shift[1]);
                        let mut checked = object.clone();
                        checked["pose"] = drawn.clone();
                        super::movement::object(&checked)?;
                        raised = true;
                        break;
                    }
                    if node["parent"].is_null() {
                        break;
                    }
                    node = self
                        .objects
                        .iter()
                        .find(|o| o["handle"] == node["parent"])?;
                }
                raised |= !target["group"].is_null() && object["group"] == target["group"];
            }
            let mut row = binding.clone();
            for key in ["order", "group", "bounds", "pose", "flags"] {
                row[key] = object[key].clone();
            }
            row["drawn"] = drawn;
            row["raised"] = raised.into();
            rows.push(row);
        }
        Some(rows)
    }

    fn publish(&mut self, movement: &mut Movement, effects: &mut Vec<Value>) {
        let Some((frame, sequence)) = self.picture else {
            return;
        };
        let Some(rows) = self.rows() else {
            self.clear(movement, effects);
            return;
        };
        if rows == self.published {
            return;
        }
        if rows.is_empty() {
            effects.push(json!({"type":"clear"}));
        } else {
            effects.push(json!({"type":"replace","frame":frame,"sequence":sequence,"rows":rows}));
        }
        self.published = rows;
    }

    pub(super) fn call(
        &mut self,
        method: &str,
        args: &Object,
        view: u32,
        now: u32,
        flags: &Value,
        movement: &mut Movement,
        choices_expire: Option<u32>,
    ) -> CoreResult {
        let mut effects = Vec::new();
        let mut consumed = false;
        if method == "gesture_sync" {
            let prior = self.picture;
            let pending = self.pending.is_some();
            self.sync(args, view, now, movement, &mut effects)?;
            if prior != self.picture || (pending && self.pending.is_none()) {
                self.publish(movement, &mut effects);
            }
        } else {
            let event = required(args, "event")?;
            match event["type"].as_str().ok_or("invalid_input")? {
                "sent" => self.outcomes.sent(event)?,
                "result" => self.outcomes.result(event)?,
                "cancel" => self.clear(movement, &mut effects),
                _ => {
                    self.expire(now, movement, &mut effects);
                    let before = self.pointers.motion(&self.objects);
                    consumed = self.pointers.event(
                        event,
                        now,
                        flags,
                        &self.published,
                        &mut self.outcomes,
                        &mut effects,
                    )?;
                    if self.pointers.motion(&self.objects) != before {
                        self.publish(movement, &mut effects);
                    }
                }
            }
        }
        let pending_ids = self.pending.as_ref().map_or(&[][..], |w| &w.ids);
        let next = [
            self.pointers.deadline(),
            choices_expire,
            self.expires,
            self.pending
                .as_ref()
                .map(|w| w.received.saturating_add(500)),
        ]
        .into_iter()
        .flatten()
        .min();
        let mut response = json!({"ok":true,"consumed":consumed,"capture":self.pointers.capture(),
            "activeIds":ids(&self.objects),"pendingIds":pending_ids,"nextMs":next,"effects":effects});
        self.outcomes.drain(&mut response);
        Ok(response)
    }
}
