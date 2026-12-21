//! Whole snapshots only. A receiver supplies current, unique visual roots for the
//! requested instances and invalidates their generation on hierarchy changes.
use super::{exact, id, number, wire, Object};
use crate::{required, CoreResult};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet, VecDeque};

// Never evict a generation and allow a removed identity to reappear in this view.
const MAX_HANDLES: usize = 4096;

#[derive(Default)]
pub(super) struct Movement {
    sequence: u32,
    frame: u32,
    accepted: VecDeque<u32>,
    refreshed: u32,
    generations: BTreeMap<String, u32>,
    // Preserve identity across a timeout or resize without preserving the grant.
    current: Vec<Value>,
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

pub(super) fn object(v: &Value) -> Option<()> {
    exact(
        v,
        &[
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
        ],
    )?;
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

fn validate(objects: &[Value]) -> Option<()> {
    let mut parents = BTreeMap::new();
    let mut instances = BTreeSet::new();
    for item in objects {
        object(item)?;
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

pub(super) fn snapshot(view: u32, v: &Value) -> Option<(u32, u32)> {
    exact(
        v,
        &["type", "viewGeneration", "sequence", "frame", "objects"],
    )?;
    (v["type"] == "objects" && number(&v["viewGeneration"])? == view).then_some(())?;
    validate(v["objects"].as_array()?)?;
    Some((
        number(&v["frame"]).filter(|n| *n < u32::MAX)?,
        positive(&v["sequence"])?,
    ))
}

impl Movement {
    // Reject impossible candidates before they can evict a waiting full picture.
    // Root and item-generation evidence is deliberately deferred until apply.
    pub(super) fn candidate(&self, view: u32, v: &Value) -> Option<(u32, u32)> {
        let (frame, sequence) = snapshot(view, v)?;
        if frame < self.frame || sequence <= self.sequence {
            return None;
        }
        let mut count = self.generations.len();
        for obj in v["objects"].as_array()? {
            let handle = id(&obj["handle"])?;
            let generation = positive(&obj["generation"])?;
            if let Some(&last) = self.generations.get(handle) {
                if generation < last
                    || (generation == last
                        && !self.current.iter().any(|old| {
                            old["handle"] == handle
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
            return Ok(self.clear());
        }
        if self.active && resolve(&self.current, roots).as_ref() != Some(&self.current) {
            // A partial loss cancels the grant, but unaffected siblings may
            // still refresh at the same generation in the next full snapshot.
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
            return Ok(self.clear());
        }
        if !self.active || now - self.refreshed >= 500 {
            return Ok(self.clear());
        }
        Ok(json!({"ok":true,"active":true,"cancel":false}))
    }

    pub(super) fn update(&mut self, view: u32, now: u32, raw: &str, args: &Object) -> CoreResult {
        let (frame, roots) = picture(args)?;
        // Waiting for the associated picture must not extend a grant.
        let received = number(required(args, "receivedMs")?)
            .filter(|t| *t <= now)
            .ok_or("invalid_input")?;
        if now - received >= 500 || received < self.refreshed {
            return Err("stale_snapshot");
        }
        let v = wire::parse_bounded(raw, 32768).ok_or("invalid_snapshot")?;
        exact(
            &v,
            &["type", "viewGeneration", "sequence", "frame", "objects"],
        )
        .ok_or("invalid_snapshot")?;
        let sequence = positive(&v["sequence"]).ok_or("invalid_snapshot")?;
        if v["type"] != "objects" || number(&v["viewGeneration"]) != Some(view) {
            return Err("invalid_snapshot");
        }
        if frame < self.frame || number(&v["frame"]) != Some(frame) || sequence <= self.sequence {
            return Err("stale_frame");
        }
        let objects = v["objects"].as_array().ok_or("invalid_snapshot")?;
        validate(objects).ok_or("invalid_snapshot")?;
        let bindings = resolve(objects, roots).ok_or("invalid_binding")?;
        let mut count = self.generations.len();
        let mut updates = Vec::with_capacity(bindings.len());
        for binding in &bindings {
            let handle = id(&binding["handle"]).ok_or("invalid_snapshot")?;
            let generation = positive(&binding["generation"]).ok_or("invalid_snapshot")?;
            updates.push((handle.to_owned(), generation));
            if let Some(&last) = self.generations.get(handle) {
                if generation < last || (generation == last && !self.current.contains(binding)) {
                    return Err("stale_generation");
                }
            } else {
                count += 1;
            }
        }
        if count > MAX_HANDLES {
            return Err("handle_limit");
        }
        if self.accepted.len() == 60 && now - self.accepted[0] < 1000 {
            return Err("rate_limit");
        }
        let cancel = self.active
            && (now - self.refreshed >= 500
                || self.current.iter().any(|old| !bindings.contains(old)));
        self.accepted.retain(|t| now - t < 1000);
        self.accepted.push_back(now);
        self.refreshed = received;
        self.sequence = sequence;
        self.frame = frame;
        self.generations.extend(updates);
        self.active = !bindings.is_empty();
        self.current = bindings;
        Ok(json!({"ok":true,"cancel":cancel,"objects":objects,"bindings":self.current}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
            .to_string()
        };
        movement.update(1, 0, &update("last", 1, 1), args).unwrap();
        assert_eq!(
            movement.update(1, 0, &update("extra", 2, 1), args),
            Err("handle_limit")
        );
        assert_eq!(
            movement.update(1, 0, &update("1", 2, 1), args),
            Err("stale_generation")
        );
        movement.update(1, 0, &update("1", 2, 2), args).unwrap();
        assert_eq!(movement.generations.len(), MAX_HANDLES);
    }
}
