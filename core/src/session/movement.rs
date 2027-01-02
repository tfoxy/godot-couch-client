//! Whole snapshots only. A receiver supplies current, unique visual roots for the
//! requested instances and invalidates their generation on hierarchy changes.
use super::{drop_extras, exact, id, number, wire, Extensions, Object};
use crate::{required, schema::retain_fields, CoreResult};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, VecDeque};

// Never evict a generation and allow a removed identity to reappear in this view.
const MAX_HANDLES: usize = 4096;

#[derive(Default)]
pub(super) struct Movement {
    sequence: u32,
    frame: u32,
    // The frame of the last snapshot taken, which can be older than `frame`.
    recorded: u32,
    accepted: VecDeque<u32>,
    refreshed: u32,
    generations: BTreeMap<String, u32>,
    // Preserve identity across a timeout or resize without preserving the grant.
    // Both roles share the generation budget and exact binding history.
    // Writable rows form a prefix. Only those participate in B capture.
    current: Vec<Value>,
    writable: usize,
    evidence_enabled: bool,
    drag_continuity: bool,
    pub(super) tolerant: bool,
    active: bool,
}

fn positive(v: &Value) -> Option<u32> {
    number(v).filter(|n| *n != 0)
}

pub(super) fn geometry<const N: usize>(v: &Value) -> Option<[f32; N]> {
    let mut result = [0.; N];
    let array = v.as_array()?;
    (array.len() == N).then_some(())?;
    for (out, value) in result.iter_mut().zip(array) {
        *out = value.as_f64()? as f32;
        out.is_finite().then_some(())?;
    }
    Some(result)
}

const FIELDS: &[&str] = &[
    "handle",
    "generation",
    "instanceId",
    "parent",
    "group",
    "order",
    "bounds",
    "pose",
    "flags",
    "bits",
    "focus",
    "lift",
];

// Fields that a later minor added to a row or its drag source.
pub(super) fn drop_row_extras(row: &mut Value) {
    if let Some(map) = row.as_object_mut() {
        map.retain(|k, _| k == "drag" || FIELDS.contains(&k.as_str()));
        if let Some(drag) = map.get_mut("drag") {
            retain_fields(drag, &["id", "held"]);
        }
    }
}

pub(super) fn object(v: &Value) -> Option<()> {
    if let Some(drag) = v.get("drag") {
        let row = v.as_object()?;
        (row.len() == FIELDS.len() + 1 && FIELDS.iter().all(|k| row.contains_key(*k)))
            .then_some(())?;
        exact(drag, &["id", "held"])?;
        id(&drag["id"])?;
        id(&v["group"])?;
        match (drag["held"].as_bool()?, number(&v["flags"])?) {
            (false, 11 | 15) | (true, 1) => {}
            _ => return None,
        }
    } else {
        exact(v, FIELDS)?;
    }
    id(&v["handle"])?;
    positive(&v["generation"])?;
    id(&v["instanceId"])?;
    if !v["group"].is_null() {
        id(&v["group"])?;
    }
    number(&v["order"])?;
    number(&v["bits"])?;
    (number(&v["flags"])? <= 15).then_some(())?;
    geometry::<2>(&v["focus"])?;
    geometry::<2>(&v["lift"])?;
    check_pose(geometry(&v["bounds"])?, geometry(&v["pose"])?)
}

pub(super) fn check_pose([x, y, w, h]: [f32; 4], [a, b, c, d, e, f]: [f32; 6]) -> Option<()> {
    let det = a * d - b * c;
    if w <= 0. || h <= 0. || det == 0. || !det.is_finite() {
        return None;
    }
    for n in [d, -b, -c, a, c * f - d * e, b * e - a * f] {
        (n / det).is_finite().then_some(())?;
    }
    for u in [x, x + w] {
        for v in [y, y + h] {
            ((a * u + c * v + e).is_finite() && (b * u + d * v + f).is_finite()).then_some(())?;
        }
    }
    Some(())
}

fn validate(objects: &[Value], drag_continuity: bool) -> Option<()> {
    let mut drags = BTreeSet::new();
    let mut parents = BTreeMap::new();
    let mut instances = BTreeSet::new();
    for item in objects {
        object(item)?;
        if let Some(drag) = item.get("drag") {
            (drag_continuity && drags.insert(id(&drag["id"])?)).then_some(())?;
        }
        instances.insert(id(&item["instanceId"])?).then_some(())?;
        let parent = &item["parent"];
        let parent = if parent.is_null() {
            None
        } else {
            Some(id(parent)?)
        };
        if parents.insert(id(&item["handle"])?, parent).is_some() {
            return None;
        }
    }
    for mut parent in parents.values().copied() {
        for _ in 0..objects.len() {
            let Some(handle) = parent else { break };
            parent = *parents.get(handle)?;
        }
        if parent.is_some() {
            return None;
        }
    }
    Some(())
}

fn picture(args: &Object) -> Result<(u32, &[Value]), &'static str> {
    let frame = number(required(args, "appliedFrame")?)
        .filter(|n| *n < u32::MAX)
        .ok_or("invalid_input")?;
    let roots = required(args, "roots")?.as_array().ok_or("invalid_input")?;
    Ok((frame, roots))
}

fn resolve(objects: &[Value], roots: &[Value]) -> Option<Vec<Value>> {
    if roots.len() != objects.len() {
        return None;
    }
    let mut by_instance = BTreeMap::new();
    let mut items = BTreeSet::new();
    for root in roots {
        exact(root, &["instanceId", "root", "itemGeneration"])?;
        items.insert(id(&root["root"])?).then_some(())?;
        positive(&root["itemGeneration"])?;
        if by_instance.insert(id(&root["instanceId"])?, root).is_some() {
            return None;
        }
    }
    objects
        .iter()
        .map(|o| {
            let r = by_instance.get(id(&o["instanceId"])?)?;
            Some(
                json!({"handle":o["handle"],"generation":positive(&o["generation"])?,"parent":o["parent"],
            "instanceId":o["instanceId"],"root":r["root"],"itemGeneration":positive(&r["itemGeneration"])?}),
            )
        })
        .collect()
}

// Classify an already revoked grant. Complete resolution also rules out
// missing, duplicated or ambiguous roots. A higher receiver generation is
// evidence of a hierarchy change, never authority to keep the old binding.
pub(super) fn generations_advanced(bindings: &[Value], roots: &Value) -> bool {
    let Some(next) = roots.as_array().and_then(|rows| resolve(bindings, rows)) else {
        return false;
    };
    let mut advanced = false;
    for (old, new) in bindings.iter().zip(next) {
        let before = positive(&old["itemGeneration"]);
        let after = positive(&new["itemGeneration"]);
        if old["root"] != new["root"] || after < before {
            return false;
        }
        advanced |= after > before;
    }
    advanced
}

pub(super) fn snapshot(view: u32, v: &Value, drag_continuity: bool) -> Option<(u32, u32)> {
    exact(
        v,
        &["type", "viewGeneration", "sequence", "frame", "objects"],
    )?;
    (v["type"] == "objects" && number(&v["viewGeneration"])? == view).then_some(())?;
    validate(v["objects"].as_array()?, drag_continuity)?;
    Some((
        number(&v["frame"]).filter(|n| *n < u32::MAX)?,
        positive(&v["sequence"])?,
    ))
}

pub(super) fn evidence(o: &Value) -> bool {
    o["group"].is_null() && matches!(number(&o["flags"]), Some(0 | 1))
}

impl Movement {
    /// Whether this row only reports, and gives no right to move anything.
    pub(super) fn observes(&self, row: &Value) -> bool {
        self.evidence_enabled && evidence(row)
    }

    // Starting a predictor can reclassify an old writable record before the
    // next snapshot arrives. It must pass full candidate validation again.
    pub(super) fn entirely_writable(&self, objects: &[Value]) -> bool {
        self.writable == self.current.len()
            && (!self.evidence_enabled || objects.iter().all(|row| !evidence(row)))
    }

    pub(super) fn enable_drag_continuity(&mut self) {
        self.drag_continuity = true;
    }

    pub(super) fn enable_tolerance(&mut self) {
        self.tolerant = true;
    }

    pub(super) fn enable_evidence(&mut self) {
        // In-flight A frames can still arrive after the downgrade to B.
        self.evidence_enabled = true;
    }

    pub(super) fn writable(&self) -> usize {
        self.writable
    }

    fn same_role(&self, old_index: usize, readonly: bool) -> bool {
        (old_index >= self.writable) == readonly
    }

    pub(super) fn counters(&self, frame: u32, sequence: u32) -> bool {
        frame < u32::MAX && frame >= self.recorded && sequence > self.sequence
    }

    // A previously accepted, entirely writable snapshot with unchanged bindings.
    pub(super) fn same_check(&self, now: u32, frame: u32) -> bool {
        self.active
            && self.writable == self.current.len()
            && frame >= self.frame
            && now - self.refreshed < 500
    }

    pub(super) fn same_update(&self, now: u32, received: u32, record: u32, sequence: u32) -> bool {
        received >= self.refreshed
            && now - received < 500
            && self.counters(record, sequence)
            && !self.rate_limited(now)
    }

    pub(super) fn same_picture(&mut self, frame: u32) {
        self.frame = frame;
    }

    pub(super) fn refresh(
        &mut self,
        now: u32,
        received: u32,
        frame: u32,
        record: u32,
        sequence: u32,
    ) {
        self.accepted.retain(|t| now - t < 1000);
        self.accepted.push_back(now);
        self.refreshed = received;
        self.sequence = sequence;
        self.frame = frame;
        self.recorded = record;
    }

    fn rate_limited(&self, now: u32) -> bool {
        self.accepted.len() == 60 && now - self.accepted[0] < 1000
    }

    // Reject impossible candidates before they can evict a waiting full picture.
    // Root and item-generation evidence is deliberately deferred until apply.
    pub(super) fn candidate(&self, view: u32, v: &Value) -> Option<(u32, u32)> {
        let (frame, sequence) = snapshot(view, v, self.drag_continuity)?;
        if !self.counters(frame, sequence) {
            return None;
        }
        let mut count = self.generations.len();
        for obj in v["objects"].as_array()? {
            let handle = id(&obj["handle"])?;
            let generation = positive(&obj["generation"])?;
            if let Some(&last) = self.generations.get(handle) {
                if generation < last
                    || (generation == last
                        && !self.current.iter().enumerate().any(|(index, old)| {
                            self.same_role(index, self.evidence_enabled && evidence(obj))
                                && old["handle"] == handle
                                && old["instanceId"] == obj["instanceId"]
                                && old["parent"] == obj["parent"]
                        }))
                {
                    return None;
                }
            } else {
                count += 1;
            }
        }
        (count <= MAX_HANDLES).then_some((frame, sequence))
    }

    pub(super) fn clear(&mut self) -> Value {
        let cancel = std::mem::take(&mut self.active);
        json!({"ok":true,"active":false,"cancel":cancel})
    }

    pub(super) fn check(&mut self, now: u32, args: &Object) -> CoreResult {
        let (frame, roots) = picture(args)?;
        if frame < self.frame {
            return Err("stale_frame");
        }
        self.frame = frame;
        if self.active && roots.len() > wire::LIMIT {
            self.current.clear();
            self.writable = 0;
            return Ok(self.clear());
        }
        let active = &self.current[..self.writable];
        if self.active && resolve(active, roots).as_deref() != Some(active) {
            // A partial loss cancels the grant, but unaffected siblings may
            // still refresh at the same generation in the next full snapshot.
            let observers = self.current.split_off(self.writable);
            self.current.retain(|binding| {
                let mut matches = roots.iter().filter(|r| {
                    r["instanceId"] == binding["instanceId"] || r["root"] == binding["root"]
                });
                matches.next().is_some_and(|r| {
                    exact(r, &["instanceId", "root", "itemGeneration"]).is_some()
                        && r["instanceId"] == binding["instanceId"]
                        && r["root"] == binding["root"]
                        && positive(&r["itemGeneration"]) == positive(&binding["itemGeneration"])
                        && matches.next().is_none()
                })
            });
            self.writable = self.current.len();
            self.current.extend(observers);
            return Ok(self.clear());
        }
        if !self.active || now - self.refreshed >= 500 {
            return Ok(self.clear());
        }
        Ok(json!({"ok":true,"active":true,"cancel":false}))
    }

    /// `record` is the frame the snapshot names: that of the applied picture, or
    /// an earlier one for which the caller has shown that `roots` held then too.
    pub(super) fn update(
        &mut self,
        view: u32,
        now: u32,
        mut v: Value,
        record: u32,
        args: &Object,
    ) -> CoreResult {
        let (frame, roots) = picture(args)?;
        // Waiting for the associated picture must not extend a grant.
        let received = number(required(args, "receivedMs")?)
            .filter(|t| *t <= now)
            .ok_or("invalid_input")?;
        if now - received >= 500 || received < self.refreshed {
            return Err("stale_snapshot");
        }
        if self.tolerant {
            drop_extras(&mut v, Extensions::default());
        }
        exact(
            &v,
            &["type", "viewGeneration", "sequence", "frame", "objects"],
        )
        .ok_or("invalid_snapshot")?;
        let sequence = positive(&v["sequence"]).ok_or("invalid_snapshot")?;
        if v["type"] != "objects" || number(&v["viewGeneration"]) != Some(view) {
            return Err("invalid_snapshot");
        }
        if frame < self.frame
            || record > frame
            || record < self.recorded
            || number(&v["frame"]) != Some(record)
            || sequence <= self.sequence
        {
            return Err("stale_frame");
        }
        let objects = v["objects"].as_array_mut().ok_or("invalid_snapshot")?;
        validate(objects, self.drag_continuity).ok_or("invalid_snapshot")?;
        let mut writable = objects.len();
        if self.evidence_enabled {
            objects.sort_by_key(evidence);
            writable = objects.partition_point(|o| !evidence(o));
            if writable != objects.len() {
                // Neither role may depend on a parent from the other set.
                validate(&objects[..writable], self.drag_continuity).ok_or("invalid_snapshot")?;
                validate(&objects[writable..], self.drag_continuity).ok_or("invalid_snapshot")?;
            }
        }
        let bindings = resolve(objects, roots).ok_or("invalid_binding")?;
        let mut count = self.generations.len();
        let mut updates = Vec::with_capacity(bindings.len());
        for (index, binding) in bindings.iter().enumerate() {
            let handle = id(&binding["handle"]).ok_or("invalid_snapshot")?;
            let generation = positive(&binding["generation"]).ok_or("invalid_snapshot")?;
            updates.push((handle.to_owned(), generation));
            if let Some(&last) = self.generations.get(handle) {
                if generation < last
                    || (generation == last
                        && !self.current.iter().enumerate().any(|(old_index, old)| {
                            old == binding && self.same_role(old_index, index >= writable)
                        }))
                {
                    return Err("stale_generation");
                }
            } else {
                count += 1;
            }
        }
        if count > MAX_HANDLES {
            return Err("handle_limit");
        }
        if self.rate_limited(now) {
            return Err("rate_limit");
        }
        let cancel = self.active
            && (now - self.refreshed >= 500
                || self.current[..self.writable]
                    .iter()
                    .any(|old| !bindings[..writable].contains(old)));
        self.refresh(now, received, frame, record, sequence);
        self.generations.extend(updates);
        self.active = writable != 0;
        self.writable = writable;
        self.current = bindings;
        Ok(json!({"ok":true,"cancel":cancel,"objects":objects,"bindings":self.current}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_advancing_root_cannot_hide_a_regressing_sibling() {
        let bindings = [
            json!({"instanceId":"a","handle":"first","root":"r1","itemGeneration":2,"generation":1,"parent":null}),
            json!({"instanceId":"b","handle":"second","root":"r2","itemGeneration":2,"generation":1,"parent":null}),
        ];
        let mut roots = json!([
            {"instanceId":"b","root":"r2","itemGeneration":2},
            {"instanceId":"a","root":"r1","itemGeneration":3}
        ]);
        assert!(generations_advanced(&bindings, &roots));
        roots[0]["itemGeneration"] = 1.into();
        assert!(!generations_advanced(&bindings, &roots));
    }

    #[test]
    fn bounded_history_never_evicts_an_old_handle() {
        let mut movement = Movement::default();
        for i in 1..MAX_HANDLES {
            movement.generations.insert(i.to_string(), 1);
        }
        let args = json!({"appliedFrame":7,"receivedMs":0,
            "roots":[{"instanceId":"s","root":"r","itemGeneration":1}]});
        let args = args.as_object().unwrap();
        let update = |handle: &str, sequence: u32, generation: u32| {
            json!({"type":"objects","viewGeneration":1,"sequence":sequence,"frame":7,
                "objects":[{"handle":handle,"generation":generation,"instanceId":"s",
                "parent":null,"group":null,"order":0,"flags":1,"bits":0,
                "bounds":[0,0,1,1],"pose":[1,0,0,1,0,0],"focus":[0,0],"lift":[0,0]}]})
        };
        movement
            .update(1, 0, update("last", 1, 1), 7, args)
            .unwrap();
        assert_eq!(
            movement.update(1, 0, update("extra", 2, 1), 7, args),
            Err("handle_limit")
        );
        assert_eq!(
            movement.update(1, 0, update("1", 2, 1), 7, args),
            Err("stale_generation")
        );
        movement.update(1, 0, update("1", 2, 2), 7, args).unwrap();
        assert_eq!(movement.generations.len(), MAX_HANDLES);
    }
}
