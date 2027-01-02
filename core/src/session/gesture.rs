//! The profile owns a single handoff between host snapshots, applied receiver
//! evidence and local input. Neither network arrival nor redraw advances a picture.
mod outcomes;
mod pointer;
mod prediction;

use super::{
    exact, id,
    movement::{generations_advanced, geometry, object, Movement},
    number,
    wire::{self, LIMIT},
    Object,
};
use crate::{required, CoreResult};
use outcomes::Outcomes;
use pointer::Pointers;
use serde_json::{json, Value};
use std::{collections::VecDeque, sync::Arc};

type Point = [f64; 2];
// Sparse deviations from the nominal poses, indexed by the current grant.
type ActualPoses = Vec<(usize, [f32; 6])>;

fn point(value: &Value) -> Option<Point> {
    geometry::<2>(value)?;
    Some([value[0].as_f64()?, value[1].as_f64()?])
}

// Each row is absolute. A granted child receives the same translation
// as its granted ancestor only once, independently of its local rotation.
fn ordinary_pose(
    object: &Value,
    grants: &[Value],
    motion: Option<(&Value, Point)>,
) -> Option<(Value, bool)> {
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
            node = grants.iter().find(|o| o["handle"] == node["parent"])?;
        }
        raised |= !target["group"].is_null() && object["group"] == target["group"];
    }
    Some((drawn, raised))
}

/// What the host's `gestures` change in this service. `returnsCanceled` is the
/// control handle's.
#[derive(Clone, Copy, PartialEq)]
pub(super) struct HostGestures {
    one_tap_acts: bool,
    release_clears_focus: bool,
    peek_lift: f64,
    drag_lift: f64,
}

impl HostGestures {
    pub(super) fn parse(v: &Value) -> Option<Self> {
        super::host_gestures(v)?;
        Some(Self {
            one_tap_acts: v["oneTapActs"].as_bool()?,
            release_clears_focus: v["releaseClearsFocus"].as_bool()?,
            peek_lift: v["peekLift"].as_f64()?,
            drag_lift: v["dragLift"].as_f64()?,
        })
    }
}

#[derive(Default)]
pub(super) struct Gestures {
    pending: Option<Waiting>,
    last_record: Option<Arc<Record>>,
    accepted_record: Option<Arc<Record>>,
    rest_evidence: Option<RestEvidence>,
    // A queued but later discarded record must not be replayed after a reset.
    highest: u32,
    arrivals: VecDeque<u32>,
    picture: Option<(u32, u32)>,
    // The last few pictures, each with the roots the records' objects had in it.
    seen: VecDeque<Seen>,
    expires: Option<u32>,
    objects: Vec<Value>,
    bindings: Vec<Value>,
    published: Vec<Value>,
    // The receiver may have rounded its actual host pose differently.
    actual_poses: ActualPoses,
    pointers: Pointers,
    outcomes: Outcomes,
    // The host's gestures changed after the last drawing.
    stale: bool,
}

struct Record {
    text: String,
    ids: Vec<Value>,
    poses: Vec<Value>,
}

struct Waiting {
    record: Arc<Record>,
    frame: u32,
    sequence: u32,
    received: u32,
    same: bool,
}

impl Waiting {
    fn parse(&self) -> Option<Value> {
        let mut full = wire::parse_bounded(&self.record.text, 32768)?;
        if self.same {
            full["frame"] = self.frame.into();
            full["sequence"] = self.sequence.into();
        }
        Some(full)
    }
}

// The complete last receiver evidence matched the active grant. An exact
// record uses the host pose; a late one keeps it if the receiver agrees in
// binary32. Either can require a new published table.
struct RestEvidence {
    roots: Arc<Vec<Value>>,
    exact_pose: bool,
    late_pose: bool,
}

struct Seen {
    frame: u32,
    sequence: u32,
    roots: Arc<Vec<Value>>,
}

// A record can still count eight pictures late; the present one is kept too.
const SEEN: usize = 9;

fn rows(args: &Object, key: &str) -> Vec<Value> {
    args.get(key)
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default()
}

// The one row of this object. Two of them prove nothing.
fn row<'a>(rows: &'a [Value], instance: &Value) -> Option<&'a Value> {
    let mut found = rows.iter().filter(|row| row["instanceId"] == *instance);
    let row = found.next()?;
    found.next().is_none().then_some(row)
}

fn pose_bits(pose: &Value) -> Option<[u32; 6]> {
    geometry::<6>(pose).map(|p| p.map(f32::to_bits))
}

fn ids(objects: &[Value]) -> Vec<Value> {
    objects.iter().map(|o| o["instanceId"].clone()).collect()
}

impl Gestures {
    /// Obey the host's `gestures` from now on. A gesture in progress goes on.
    pub(super) fn set_host(&mut self, host: HostGestures) {
        if self.pointers.host != Some(host) {
            self.pointers.host = Some(host);
            self.stale = true;
            // A predicted pose still has the old lift. The layout stays.
            if let Some(p) = &mut self.outcomes.prediction {
                p.invalidate();
            }
        }
    }

    /// Forget everything but the host's `gestures`, which last as the view does.
    pub(super) fn reset(&mut self) {
        let host = self.pointers.host;
        *self = Self::default();
        self.pointers.host = host;
    }

    pub(super) fn queue(
        &mut self,
        now: u32,
        frame: u32,
        sequence: u32,
        raw: &str,
        record: &Value,
    ) -> Option<Value> {
        if !self.admit(now, frame, sequence) {
            return None;
        }
        let objects = record["objects"].as_array()?;
        let record = Arc::new(Record {
            text: raw.to_owned(),
            ids: ids(objects),
            poses: objects.iter().map(|o| o["pose"].clone()).collect(),
        });
        let reply = json!({"ok":true,"route":"objects","frame":frame,"ids":record.ids,
            "expiresMs":now.saturating_add(500)});
        self.last_record = Some(record.clone());
        self.pending = Some(Waiting {
            record,
            frame,
            sequence,
            received: now,
            same: false,
        });
        Some(reply)
    }

    fn admit(&mut self, now: u32, frame: u32, sequence: u32) -> bool {
        if sequence <= self.highest || self.pending.as_ref().is_some_and(|w| frame < w.frame) {
            return false;
        }
        self.arrivals.retain(|t| now - t < 1000);
        if self.arrivals.len() == 60 {
            return false;
        }
        self.arrivals.push_back(now);
        self.highest = sequence;
        true
    }

    pub(super) fn forget_record(&mut self) {
        self.last_record = None;
        self.rest_evidence = None;
    }

    fn at_rest(&self, now: u32, movement: &Movement) -> bool {
        !self.stale
            && self.pointers.at_rest()
            && self.outcomes.at_rest()
            && self.expires.is_some_and(|deadline| now < deadline)
            && self.pending.as_ref().is_none_or(|w| w.same)
            && !self.objects.is_empty()
            && movement.entirely_writable(&self.objects)
            && self
                .last_record
                .as_ref()
                .zip(self.accepted_record.as_ref())
                .is_some_and(|(last, accepted)| {
                    Arc::ptr_eq(last, accepted) && last.ids.len() == self.objects.len()
                })
    }

    pub(super) fn queue_same(
        &mut self,
        now: u32,
        args: &Object,
        movement: &Movement,
    ) -> &'static str {
        if !self.at_rest(now, movement) {
            return "full";
        }
        let Some(frame) = args.get("frame").and_then(number) else {
            return "ignored";
        };
        let Some(sequence) = args.get("sequence").and_then(number) else {
            return "ignored";
        };
        if !movement.counters(frame, sequence) || !self.admit(now, frame, sequence) {
            return "ignored";
        }
        self.pending = Some(Waiting {
            record: self.last_record.as_ref().unwrap().clone(),
            frame,
            sequence,
            received: now,
            same: true,
        });
        "same"
    }

    fn clear(&mut self, movement: &mut Movement, effects: &mut Vec<Value>) {
        self.pointers.cancel(&mut self.outcomes, effects);
        self.pending = None;
        self.expires = None;
        self.revoke(movement, effects);
    }

    fn revoke(&mut self, movement: &mut Movement, effects: &mut Vec<Value>) {
        if let Some(p) = &mut self.outcomes.prediction {
            p.invalidate();
            p.clear_grants();
        }
        self.accepted_record = None;
        self.rest_evidence = None;
        self.objects.clear();
        self.bindings.clear();
        self.actual_poses.clear();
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

    // A record whose picture has been replaced still counts if each of its
    // objects had the same root in the last picture up to the record's as it has
    // now. Item generations only grow, so it had it in between as well.
    // Gives the record, its writable rows with the poses of the present
    // picture, and its roots.
    // Nothing is taken from the record before all of this holds.
    fn late(&self, movement: &Movement, record: &Waiting, args: &Object) -> Option<(Value, Value)> {
        let now = args.get("recentRoots")?.as_array()?;
        let poses = args.get("recentPoses")?.as_array()?;
        let then = self.seen.iter().rev().find(|s| s.frame <= record.frame)?;
        let mut full = record.parse()?;
        let mut roots = Vec::with_capacity(record.record.ids.len());
        for item in full["objects"].as_array_mut()? {
            let id = &item["instanceId"];
            let new = row(now, id)?;
            let same = |other: &Value| {
                (other["root"] == new["root"]
                    && number(&other["itemGeneration"])? == number(&new["itemGeneration"])?)
                .then_some(())
            };
            same(row(&then.roots, id)?)?;
            roots.push(new.clone());
            // A row that only reports is never drawn, so it needs no place.
            if !movement.observes(item) {
                let drawn = row(poses, id)?;
                same(drawn)?;
                // Keep the host spelling when both describe the same binary32 pose.
                if pose_bits(&item["pose"]) != pose_bits(&drawn["pose"]) {
                    item["pose"] = drawn["pose"].clone();
                }
            }
        }
        Some((full, Value::Array(roots)))
    }

    // The sequence of the transaction that drew a record's picture. For one the
    // client skipped, a free number below that of the next, as the predictor
    // reads only rising sequences.
    fn sequence(&self, frame: u32, last: Option<(u32, u32)>) -> Option<u32> {
        let at = self.seen.iter().rposition(|s| s.frame <= frame)?;
        let then = &self.seen[at];
        if then.frame == frame {
            return Some(then.sequence);
        }
        // The lowest one, so that later records find room as well.
        let free = match last {
            Some((shown, _)) if shown >= frame => return None,
            Some((_, sequence)) => then.sequence.max(sequence.checked_add(1)?),
            None => then.sequence,
        };
        (free < self.seen.get(at + 1)?.sequence).then_some(free)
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
            // Compare the binary32 components, including signed zeros.
            if pose_bits(&row["pose"])? != pose_bits(&item["pose"])? {
                item["pose"] = row["pose"].clone();
                object(item)?;
            }
        }
        Some(())
    }

    // Waiting preserves a single receiver identity for observation only.
    // A missing pose or another hierarchy change withdraws even that reservation.
    fn watch_valid(&self, roots: &Value, poses: &Value, first: bool) -> bool {
        let Some(watch) = self.pointers.watch() else {
            return true;
        };
        let (Some(roots), Some(poses)) = (roots.as_array(), poses.as_array()) else {
            return false;
        };
        if (!first && roots.len() != 1) || poses.len() != roots.len() {
            return false;
        }
        let Some(row) = roots.iter().find(|row| pointer::matches_root(watch, row)) else {
            return false;
        };
        let Some(pose) = poses.iter().find(|row| pointer::matches_root(watch, row)) else {
            return false;
        };
        exact(row, &["instanceId", "root", "itemGeneration"]).is_some()
            && exact(pose, &["instanceId", "root", "itemGeneration", "pose"]).is_some()
            && geometry(&pose["pose"])
                .and_then(|a| super::movement::check_pose([0., 0., 1., 1.], a))
                .is_some()
    }

    fn remember(&mut self, frame: u32, sequence: u32, changed: bool, roots: Arc<Vec<Value>>) {
        // A cancel forgets the pictures, but the present one goes on.
        if changed || self.seen.is_empty() {
            if self.seen.len() == SEEN {
                self.seen.pop_front();
            }
            self.seen.push_back(Seen {
                frame,
                sequence,
                roots,
            });
        } else if let Some(last) = self.seen.back_mut() {
            // A record has come since, and may name other objects. What the picture
            // showed of the earlier ones still holds.
            if Arc::ptr_eq(&last.roots, &roots) || *last.roots == *roots {
                return;
            }
            let previous = Arc::make_mut(&mut last.roots);
            previous.retain(|old| !roots.iter().any(|r| r["instanceId"] == old["instanceId"]));
            previous.extend(roots.iter().cloned());
        }
    }

    fn cache_rest_evidence(&mut self, args: &Object, now: u32, movement: &Movement) {
        self.rest_evidence = None;
        if !self.at_rest(now, movement) || self.rows().as_ref() != Some(&self.published) {
            return;
        }
        // The shell caches the poses in recentPoses when the last record names
        // precisely the active ids, including the picture of the first grant.
        let roots = rows(args, "recentRoots");
        let poses = rows(args, "recentPoses");
        if roots.len() != self.bindings.len() || poses.len() != roots.len() {
            return;
        }
        let mut exact_pose = true;
        let mut late_pose = true;
        let record = self.last_record.as_ref().unwrap();
        for ((binding, object), host_pose) in
            self.bindings.iter().zip(&self.objects).zip(&record.poses)
        {
            let Some(root) = row(&roots, &binding["instanceId"]) else {
                return;
            };
            let Some(pose) = row(&poses, &binding["instanceId"]) else {
                return;
            };
            if !pointer::matches_root(binding, root)
                || !pointer::matches_root(binding, pose)
                || exact(root, &["instanceId", "root", "itemGeneration"]).is_none()
                || pose_bits(&pose["pose"]) != pose_bits(&object["pose"])
            {
                return;
            }
            // Signed zeros compare equal as JSON values. Also keep the spelling
            // check for a pose reflowed away from the host's and back again:
            // an exact refresh can restore the host representation.
            let host_matches = pose_bits(host_pose) == pose_bits(&object["pose"]);
            let exact = host_matches && *host_pose == object["pose"];
            exact_pose &= exact;
            late_pose &= if host_matches {
                exact
            } else {
                pose["pose"] == object["pose"]
            };
        }
        self.rest_evidence = Some(RestEvidence {
            roots: Arc::new(roots),
            exact_pose,
            late_pose,
        });
    }

    pub(super) fn sync_same(&mut self, args: &Object, now: u32, movement: &mut Movement) -> bool {
        if !self.at_rest(now, movement) {
            return false;
        }
        let Some(evidence) = &self.rest_evidence else {
            return false;
        };
        let Some(picture) = args.get("picture") else {
            return false;
        };
        if exact(picture, &["frame", "sequence"]).is_none() {
            return false;
        }
        let Some(frame) = number(&picture["frame"]).filter(|f| *f < u32::MAX) else {
            return false;
        };
        let Some(seq) = number(&picture["sequence"]) else {
            return false;
        };
        if self
            .picture
            .is_none_or(|(f, s)| frame < f || seq < s || (seq == s && frame != f))
            || !movement.same_check(now, frame)
        {
            return false;
        }
        let changed = self.picture != Some((frame, seq));
        let pending = self.pending.as_ref().filter(|w| w.frame <= frame);
        if let Some(w) = pending {
            // A new picture would evict the oldest one before testing late evidence.
            let resolves = if w.frame == frame {
                evidence.exact_pose
            } else {
                let skip = usize::from(changed && self.seen.len() == SEEN);
                evidence.late_pose
                    && self
                        .seen
                        .iter()
                        .skip(skip)
                        .rev()
                        .find(|s| s.frame <= w.frame)
                        .is_some_and(|then| {
                            Arc::ptr_eq(&then.roots, &evidence.roots)
                                || evidence.roots.iter().all(|root| {
                                    row(&then.roots, &root["instanceId"])
                                        .is_some_and(|old| pointer::matches_root(root, old))
                                })
                        })
            };
            if !resolves || !movement.same_update(now, w.received, w.frame, w.sequence) {
                return false;
            }
        }
        // Everything below has the same outcome as the full sync, with no effects.
        let roots = evidence.roots.clone();
        self.picture = Some((frame, seq));
        self.remember(frame, seq, changed, roots);
        movement.same_picture(frame);
        if self.pending.as_ref().is_some_and(|w| w.frame <= frame) {
            let w = self.pending.take().unwrap();
            movement.refresh(now, w.received, frame, w.frame, w.sequence);
            self.expires = Some(w.received.saturating_add(500));
        }
        self.outcomes.marks = movement.tolerant;
        if changed {
            self.outcomes.picture(frame, seq);
        }
        true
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
            self.seen.clear();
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
        let mut recent = rows(args, "recentRoots");
        // The granted objects too: a record that was discarded since may not have named them.
        let mut granted = rows(args, "priorRoots");
        granted.retain(|p| !recent.iter().any(|r| r["instanceId"] == p["instanceId"]));
        recent.extend(granted);
        self.remember(frame, seq, changed, Arc::new(recent));
        if let Some(p) = &mut self.outcomes.prediction {
            p.displayed = self.picture;
        }
        if changed {
            if let Some(p) = &mut self.outcomes.prediction {
                p.invalidate();
            }
        }
        let roots = required(args, "priorRoots")?;
        if self.pointers.watch().is_some()
            && !self.watch_valid(roots, required(args, "priorPoses")?, false)
        {
            self.clear(movement, effects);
            return Ok(());
        }
        let prior = json!({"appliedFrame":frame,"roots":roots});
        let checked = movement.check(now, prior.as_object().unwrap())?;
        if checked["cancel"] == true
            || (changed
                && !self.objects.is_empty()
                && self.reflow(required(args, "priorPoses")?).is_none())
        {
            let advanced = changed
                && checked["cancel"] == true
                && self.expires.is_some_and(|deadline| now < deadline)
                && generations_advanced(&self.bindings, roots);
            let suspended = advanced
                && self.pointers.suspend(&self.bindings, roots)
                && self.watch_valid(roots, required(args, "priorPoses")?, true);
            if suspended {
                // Revoke all visual grants now. Only the original deadline and
                // a pending full update may survive until the exact frame.
                self.outcomes.clear();
                self.revoke(movement, effects);
            } else {
                self.clear(movement, effects);
            }
            if advanced {
                if let Some(p) = &mut self.outcomes.prediction {
                    if p.failure.is_none() {
                        p.reset();
                    }
                }
            }
            if !suspended {
                return Ok(());
            }
        }
        self.expire(now, movement, effects);
        if self.pending.as_ref().is_some_and(|w| w.frame <= frame) {
            let pending = self.pending.take().unwrap();
            let evidence = if pending.frame < frame {
                self.late(movement, &pending, args)
            } else {
                pending
                    .parse()
                    .zip(Some(required(args, "nextRoots")?.clone()))
            };
            if let Some((full, roots)) = evidence {
                let next =
                    json!({"appliedFrame":frame, "receivedMs":pending.received, "roots":roots});
                // Validate the complete picture once. A rejected candidate
                // cannot overwrite or prolong an unaffected B drag.
                let accepted =
                    movement.update(view, now, full, pending.frame, next.as_object().unwrap());
                if let Ok(mut accepted) = accepted {
                    let mut objects = std::mem::take(accepted["objects"].as_array_mut().unwrap());
                    let mut bindings = std::mem::take(accepted["bindings"].as_array_mut().unwrap());
                    let observed = objects.split_off(movement.writable());
                    let observed_bindings = bindings.split_off(movement.writable());
                    let confirmed = self.pointers.watch().is_none()
                        || self.pointers.resume(&objects, &bindings);
                    if !confirmed || accepted["cancel"] == true || !self.pointers.eligible(&objects)
                    {
                        self.pointers.cancel(&mut self.outcomes, effects);
                    }
                    self.expires = (!objects.is_empty() || !observed.is_empty())
                        .then_some(pending.received.saturating_add(500));
                    let shown = self
                        .outcomes
                        .prediction
                        .as_ref()
                        .and_then(|p| p.last_picture);
                    let sequence = self.sequence(pending.frame, shown);
                    if let Some(p) = &mut self.outcomes.prediction {
                        if !prediction::same_objects(&self.objects, &objects)
                            || self.bindings != bindings
                        {
                            p.invalidate();
                        }
                        p.observe(observed, observed_bindings);
                        // What the host reported belongs to the record's picture.
                        if let Some(sequence) = sequence {
                            p.picture(pending.frame, sequence, &objects);
                        }
                    }
                    self.objects = objects;
                    self.bindings = bindings;
                    self.accepted_record = Some(pending.record);
                } else if self.pointers.watch().is_some() {
                    self.clear(movement, effects);
                }
            }
        }
        if self.outcomes.prediction.is_some() {
            self.cache_actual_poses(args);
        }
        if changed {
            self.outcomes.picture(frame, seq);
        }
        Ok(())
    }

    fn cache_actual_poses(&mut self, args: &Object) {
        self.actual_poses.clear();
        let poses = |key: &str, binding: &Value| {
            row(args.get(key)?.as_array()?, &binding["instanceId"])
                .filter(|pose| pointer::matches_root(binding, pose))
                .and_then(|pose| geometry::<6>(&pose["pose"]))
        };
        for (index, (binding, object)) in self.bindings.iter().zip(&self.objects).enumerate() {
            if let Some(actual) =
                poses("recentPoses", binding).or_else(|| poses("priorPoses", binding))
            {
                if Some(actual.map(f32::to_bits)) != pose_bits(&object["pose"]) {
                    self.actual_poses.push((index, actual));
                }
            }
        }
    }

    fn rows(&self) -> Option<Vec<Value>> {
        let motion = self.pointers.motion(&self.objects);
        let mut rows = Vec::with_capacity(self.objects.len());
        for (object, binding) in self.objects.iter().zip(&self.bindings) {
            let (mut drawn, mut raised) = ordinary_pose(object, &self.objects, motion)?;
            if let Some(command) = self
                .outcomes
                .prediction
                .as_ref()
                .and_then(|p| p.overrides.get(object["handle"].as_str()?))
            {
                let ops = number(&command["ops"])?;
                if ops & 1 != 0 {
                    drawn = command["pose"].clone();
                }
                raised |= ops & 2 != 0;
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
        self.stale = false;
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
        let mut snapshot = None;
        let mut current = None;
        // A minor profile is the tolerant one.
        self.outcomes.marks = movement.tolerant;
        if let Some(p) = &mut self.outcomes.prediction {
            p.now = now;
            p.displayed = self.picture;
        }
        if method == "gesture_sync" {
            let prior = self.picture;
            let pending = self.pending.is_some();
            self.sync(args, view, now, movement, &mut effects)?;
            if prior != self.picture || (pending && self.pending.is_none()) || self.stale {
                self.publish(movement, &mut effects);
            }
        } else {
            let event = required(args, "event")?;
            let kind = event["type"].as_str().ok_or("invalid_input")?;
            if !matches!(kind, "tick" | "sent" | "result") {
                self.rest_evidence = None;
            }
            match kind {
                "sent" => {
                    self.outcomes.sent(event)?;
                    self.pointers.sent(event);
                }
                "result" => {
                    self.outcomes.result(event)?;
                    if self.pointers.refused_press(event) {
                        self.clear(movement, &mut effects);
                    }
                }
                "cancel" => {
                    // The receiver may start again and count its items anew.
                    self.seen.clear();
                    self.clear(movement, &mut effects);
                    if let Some(p) = &mut self.outcomes.prediction {
                        if matches!(
                            event["reason"].as_str(),
                            Some("accessLost" | "resize" | "invalidated" | "suspended")
                        ) {
                            p.reset();
                        }
                    }
                }
                "prediction_start" => {
                    let layout = self
                        .outcomes
                        .prediction
                        .as_ref()
                        .map_or(Some(1), |p| p.next_layout())
                        .ok_or("invalid_input")?;
                    self.outcomes.prediction = Some(Box::new(
                        prediction::Prediction::start(event, layout).ok_or("invalid_input")?,
                    ));
                    movement.enable_evidence();
                    self.publish(movement, &mut effects);
                }
                "prediction_stop" => {
                    self.outcomes.prediction = None;
                    self.actual_poses.clear();
                    // The receiver may have rejected the last replace. Restore B
                    // explicitly even if its computed rows compare equal.
                    if !self.objects.is_empty() {
                        self.published.clear();
                    }
                    self.publish(movement, &mut effects);
                }
                "prediction_take" | "prediction_current" | "prediction_apply" => {
                    if event["type"] == "prediction_take" {
                        if let Some(p) = &mut self.outcomes.prediction {
                            p.ready();
                        }
                    }
                    self.expire(now, movement, &mut effects);
                    if let Some(p) = &mut self.outcomes.prediction {
                        match event["type"].as_str() {
                            Some("prediction_take") => {
                                p.drag_lift = self.pointers.host.map(|h| h.drag_lift as f32);
                                match p.take(
                                    view,
                                    self.picture,
                                    &self.objects,
                                    &self.bindings,
                                    &self.published,
                                    &event["bounds"],
                                ) {
                                    Ok(s) => snapshot = s,
                                    Err(reason) => p.problem(reason),
                                }
                            }
                            Some("prediction_current") => current = Some(p.current()),
                            _ => {
                                if p.apply(&event["batch"], &self.objects).is_none() {
                                    p.problem("invalid_batch");
                                } else {
                                    self.publish(movement, &mut effects);
                                }
                            }
                        }
                    }
                }
                _ => {
                    self.expire(now, movement, &mut effects);
                    let before = self.pointers.motion(&self.objects);
                    let held = !self.pointers.capture().is_null();
                    consumed = self.pointers.event(
                        event,
                        now,
                        flags,
                        &self.published,
                        &self.objects,
                        &self.actual_poses,
                        &mut self.outcomes,
                        &mut effects,
                    )?;
                    // A captured contact that ends without a place is a cancel too.
                    if held && event["at"].is_null() && self.pointers.capture().is_null() {
                        self.seen.clear();
                    }
                    if let Some(p) = &mut self.outcomes.prediction {
                        if let Err(reason) = p.capture_geometry(
                            &self.objects,
                            &self.bindings,
                            &self.published,
                            &event["bounds"],
                        ) {
                            p.problem(reason);
                        }
                    }
                    if self.pointers.motion(&self.objects) != before
                        || self.outcomes.prediction.is_some()
                        || self.stale
                    {
                        self.publish(movement, &mut effects);
                    }
                }
            }
        }
        let sent = args.get("event").is_some_and(|e| e["type"] == "sent");
        if !sent
            && self
                .outcomes
                .prediction
                .as_mut()
                .is_some_and(|p| std::mem::take(&mut p.restore))
        {
            self.publish(movement, &mut effects);
        }
        let fallback = self
            .outcomes
            .prediction
            .as_ref()
            .and_then(|p| p.failure)
            .filter(|_| !sent);
        if fallback.is_some() {
            self.outcomes.prediction = None;
            self.actual_poses.clear();
            self.publish(movement, &mut effects);
        }
        let pending_ids = self.pending.as_ref().map_or(&[][..], |w| &w.record.ids);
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
        let active_ids = self.pointers.watch().map_or_else(
            || ids(&self.objects),
            |watch| vec![watch["instanceId"].clone()],
        );
        let mut response = json!({"ok":true,"consumed":consumed,"capture":self.pointers.capture(),
            "activeIds":active_ids,"pendingIds":pending_ids,"nextMs":next,"effects":effects});
        if let Some(reason) = fallback {
            response["predictionFallback"] = true.into();
            response["predictionReason"] = reason.into();
        }
        if let Some(p) = &self.outcomes.prediction {
            response["evidenceIds"] = Value::Array(p.evidence_ids());
            if let Some(mut job) = snapshot {
                response["snapshot"] = job["snapshot"].take();
                if let Some(replay) = job.as_object_mut().unwrap().remove("replay") {
                    response["replay"] = replay;
                }
            }
            if let Some(value) = current {
                response["current"] = value;
            }
        }
        self.outcomes.drain(&mut response);
        if method == "gesture_sync" {
            self.cache_rest_evidence(args, now, movement);
        }
        Ok(response)
    }
}
