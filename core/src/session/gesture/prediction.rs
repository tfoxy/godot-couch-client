//! Presentation evidence for an explicitly activated predictor. The transport
//! and pointer state are independent of this queue, including on overflow.
use super::{geometry, id, json, number, Value, LIMIT};
use crate::session::movement::{check_pose, evidence};
use std::collections::{BTreeMap, BTreeSet, VecDeque};

const OPS: u32 = 1 | 2 | 8;
const IDENTITY: [f32; 6] = [1., 0., 0., 1., 0., 0.];

// Separate dictionaries give exact identities without interpreting host
// strings, converting 64-bit IDs to floats, or recycling retired IDs.
#[derive(Default)]
struct Names(BTreeMap<String, u32>);

impl Names {
    fn alias(&mut self, key: &str) -> Option<u32> {
        if let Some(&id) = self.0.get(key) {
            return Some(id);
        }
        if self.0.len() == 4096 {
            return None;
        }
        let next = self.0.len() as u32 + 1;
        self.0.insert(key.to_owned(), next);
        Some(next)
    }

    fn optional(&mut self, v: &Value) -> Option<u32> {
        if v.is_null() {
            Some(0)
        } else {
            self.alias(id(v)?)
        }
    }
}

struct Sample {
    words: [u32; 12],
    token: Option<u32>,
}

#[derive(Default)]
pub(super) struct Prediction {
    pub now: u32,
    pub failed: bool,
    presentation: [u32; 2],
    queued_bounds: Option<Vec<[f32; 4]>>,
    needs_bounds: bool,
    objects: Vec<Value>,
    bindings: Vec<Value>,
    layout: u32,
    call: u32,
    handles: Names,
    groups: Names,
    roots: Names,
    events: Vec<Sample>,
    replies: Vec<[u32; 6]>,
    requests: BTreeMap<u32, (u32, u32, u32, u32)>,
    // Only the gesture target's evidence is relevant for reconciliation.
    tracked: Option<(u32, u32)>,
    released: bool,
    history: VecDeque<[u32; 6]>,
    unsent: usize,
    last_picture: Option<u32>,
    current: Option<Value>,
    redraw: bool,
    pub overrides: BTreeMap<String, Value>,
}

impl Prediction {
    pub fn start(event: &Value, layout: u32) -> Option<Self> {
        let size = event["presentation"].as_array()?;
        let presentation = [number(size.first()?)?, number(size.get(1)?)?];
        (size.len() == 2 && !presentation.contains(&0)).then_some(Self {
            presentation,
            layout,
            ..Self::default()
        })
    }

    // A newer applied picture or pointer edit retires an in-flight batch,
    // even if the target still has the same handle.
    pub fn invalidate(&mut self) {
        self.redraw |= self.current.is_some() || !self.overrides.is_empty();
        self.current = None;
        self.overrides.clear();
    }

    pub fn next_layout(&self) -> Option<u32> {
        self.layout.checked_add(1)
    }

    pub fn reset(&mut self) {
        let Some(layout) = self.layout.checked_add(1) else {
            self.failed = true;
            return;
        };
        *self = Self {
            presentation: self.presentation,
            layout,
            now: self.now,
            call: self.call,
            ..Self::default()
        };
    }

    pub fn sample(
        &mut self,
        gesture: u32,
        pointer: u32,
        kind: u32,
        token: Option<u32>,
        handle: &str,
        generation: u32,
        drawn: [f64; 2],
        mapped: [f64; 2],
        flags: u32,
    ) {
        self.invalidate();
        if self.events.len() == LIMIT {
            self.failed = true;
            return;
        }
        let Some(h) = self.handles.alias(handle) else {
            self.failed = true;
            return;
        };
        self.needs_bounds |= matches!(kind, 1 | 3 | 4 | 5 | 6);
        if kind == 1 {
            self.tracked = Some((h, generation));
            self.released = false;
        } else if kind == 6 {
            self.released = true;
        } else if kind == 7 {
            self.tracked = None;
            self.requests.retain(|_, (g, ..)| *g != gesture);
            self.replies.retain(|reply| reply[0] != gesture);
        }
        let [x, y, u, v] =
            [drawn[0], drawn[1], mapped[0], mapped[1]].map(|coord| (coord as f32).to_bits());
        self.events.push(Sample {
            token,
            words: [
                gesture, pointer, kind, 0, h, generation, self.now, x, y, u, v, flags,
            ],
        });
    }

    pub fn sent(&mut self, token: u32, request: u32) {
        let Some(sample) = self.events.iter_mut().find(|s| s.token == Some(token)) else {
            return;
        };
        sample.words[3] = request;
        sample.token = None;
        // Cancellation still binds its balancing release before send, but
        // the abandoned gesture must never be revived by its reply.
        if sample.words[2] == 7 {
            return;
        }
        if self.requests.len() == LIMIT {
            self.failed = true;
            return;
        }
        self.requests.insert(
            request,
            (
                sample.words[0],
                sample.words[2],
                sample.words[4],
                sample.words[5],
            ),
        );
    }

    pub fn result(&mut self, request: u32, frame: u32, outcome: &str) {
        if let Some((gesture, kind, handle, generation)) = self.requests.remove(&request) {
            if self.tracked != Some((handle, generation)) {
                return;
            }
            if self.replies.len() == LIMIT {
                self.failed = true;
                return;
            }
            let code = match outcome {
                "ok" => 1,
                "refused" => 2,
                _ => 3,
            };
            self.replies
                .push([gesture, request, kind, code, frame, self.now]);
        }
    }

    // Called only when a full grant matched the actual displayed transaction.
    // Do not stamp the previous grant's bits with a newer picture number.
    pub fn picture(&mut self, frame: u32, sequence: u32, objects: &[Value]) {
        if self.last_picture == Some(sequence) {
            return;
        }
        self.last_picture = Some(sequence);
        let Some((handle, generation)) = self.tracked else {
            return;
        };
        let Some(o) = objects.iter().find(|o| {
            o["handle"].as_str().and_then(|key| self.handles.0.get(key)) == Some(&handle)
                && number(&o["generation"]) == Some(generation)
        }) else {
            self.tracked = None;
            return;
        };
        let Some(parent) = self.handles.optional(&o["parent"]) else {
            self.failed = true;
            return;
        };
        if self.unsent == LIMIT {
            self.failed = true;
            return;
        }
        if self.history.len() == LIMIT {
            self.history.pop_front();
        }
        self.history.push_back([
            sequence,
            frame,
            handle,
            generation,
            parent,
            number(&o["bits"]).unwrap(),
        ]);
        self.unsent += 1;
    }

    pub fn clear_grants(&mut self) {
        self.objects.clear();
        self.bindings.clear();
    }

    pub fn evidence_ids(&self) -> Vec<Value> {
        super::ids(&self.objects)
    }

    pub fn observe(&mut self, objects: Vec<Value>, bindings: Vec<Value>) {
        if bindings != self.bindings {
            if self.queued_bounds.is_some() {
                self.failed = true;
            }
            self.invalidate();
        }
        self.objects = objects;
        self.bindings = bindings;
    }

    fn rectangles(&self, bounds: &Value) -> Option<Vec<[f32; 4]>> {
        if self.bindings.is_empty() {
            return Some(Vec::new());
        }
        let rows = bounds.as_array()?;
        if rows.len() != self.bindings.len() {
            return None;
        }
        self.bindings
            .iter()
            .map(|b| {
                let record = rows.iter().find(|r| r["instanceId"] == b["instanceId"])?;
                if record["root"] != b["root"]
                    || number(&record["itemGeneration"]) != number(&b["itemGeneration"])
                {
                    return None;
                }
                let rect = geometry::<4>(&record["bounds"])?;
                check_pose(rect, IDENTITY)?;
                Some(rect)
            })
            .collect()
    }

    // One ABI input has just one geometry table. Never replay a queued
    // pointer path against a newer rectangle or a different set of targets.
    pub fn capture_geometry(&mut self, bounds: &Value) {
        if !std::mem::take(&mut self.needs_bounds) {
            return;
        }
        let Some(rects) = self.rectangles(bounds) else {
            self.failed = true;
            return;
        };
        if self.queued_bounds.as_ref().is_some_and(|old| *old != rects) {
            self.failed = true;
        } else {
            self.queued_bounds = Some(rects);
        }
    }

    pub fn current(&self) -> Value {
        self.current.clone().unwrap_or(Value::Null)
    }

    pub fn take(
        &mut self,
        view: u32,
        picture: Option<(u32, u32)>,
        objects: &[Value],
        bindings: &[Value],
        drawn: &[Value],
        bounds: &Value,
    ) -> Option<Option<Value>> {
        // A ready runner can have discarded a stale reply. No other actor
        // can take a snapshot, and there is no second pending call.
        if picture.is_none()
            || self.events.iter().any(|e| e.token.is_some())
            || (self.events.is_empty()
                && self.replies.is_empty()
                && self.unsent == 0
                && !self.redraw)
        {
            return Some(None);
        }
        let (frame, sequence) = picture?;
        let rects = self.rectangles(bounds)?;
        if self.queued_bounds.as_ref().is_some_and(|old| *old != rects) {
            return None;
        }
        let mut rects = rects.into_iter();
        let call = self.call.checked_add(1)?;
        let count = objects.len() + self.objects.len();
        if count > LIMIT {
            return None;
        }
        let mut data = Vec::with_capacity(16 + 28 * count);
        data.extend([
            1,
            view,
            self.layout,
            call,
            sequence,
            frame,
            self.now,
            self.presentation[0],
            self.presentation[1],
            OPS | 16,
            count as u32,
            self.events.len() as u32,
            self.replies.len() as u32,
            self.unsent as u32,
            0,
            0,
        ]);
        let mut grants = Vec::with_capacity(count);
        for (o, b) in objects
            .iter()
            .zip(bindings)
            .chain(self.objects.iter().zip(&self.bindings))
        {
            let h = self.handles.alias(id(&o["handle"])?)?;
            let parent = self.handles.optional(&o["parent"])?;
            let root = self.roots.alias(id(&b["root"])?)?;
            let group = self.groups.optional(&o["group"])?;
            let readonly = evidence(o);
            let ops = if readonly { 0 } else { OPS };
            grants.push(json!({"handle":h,"generation":b["generation"],"parent":parent,"root":root,
                "instanceId":b["instanceId"],"visual":b["root"],"itemGeneration":b["itemGeneration"],"ops":ops}));
            data.extend([
                h,
                number(&o["generation"])?,
                parent,
                root,
                group,
                number(&o["order"])?,
                number(&o["flags"])?,
                number(&o["bits"])?,
            ]);
            let (rect, host, pose) = if readonly {
                (rects.next()?, IDENTITY, IDENTITY)
            } else {
                let row = drawn.iter().find(|r| r["handle"] == o["handle"])?;
                (
                    geometry::<4>(&o["bounds"])?,
                    geometry::<6>(&o["pose"])?,
                    geometry::<6>(&row["drawn"])?,
                )
            };
            data.extend(rect.map(f32::to_bits));
            data.extend(host.map(f32::to_bits));
            data.extend(pose.map(f32::to_bits));
            data.extend(geometry::<2>(&o["focus"])?.map(f32::to_bits));
            data.extend(geometry::<2>(&o["lift"])?.map(f32::to_bits));
        }
        for sample in &self.events {
            data.extend(sample.words);
        }
        for reply in &self.replies {
            data.extend(reply);
        }
        for row in self.history.iter().skip(self.history.len() - self.unsent) {
            data.extend(row);
        }
        let mut input = String::with_capacity(data.len() * 8);
        const HEX: &[u8] = b"0123456789abcdef";
        for byte in data.into_iter().flat_map(u32::to_le_bytes) {
            input.push(HEX[(byte >> 4) as usize] as char);
            input.push(HEX[(byte & 15) as usize] as char);
        }
        self.current = Some(
            json!({"viewGeneration":view,"layout":self.layout,"call":call,
            "sequence":sequence,"frame":frame,"bindings":grants}),
        );
        self.call = call;
        self.events.clear();
        self.queued_bounds = None;
        self.replies.clear();
        self.unsent = 0;
        self.redraw = false;
        Some(Some(json!({"input":input,"bindings":grants})))
    }

    // The runner validated the binary reply. Recheck the presentation write
    // set here before replacing it, so no invalid prefix ever reaches B.
    pub fn apply(&mut self, batch: &Value, objects: &[Value]) -> Option<()> {
        if self.current.take().is_none() {
            return Some(());
        }
        let commands = batch["commands"].as_array()?;
        if batch["ok"] != true || commands.len() > LIMIT {
            return None;
        }
        let mut next = BTreeMap::new();
        let mut seen = BTreeSet::new();
        for c in commands {
            let handle = number(&c["handle"])?;
            let o = objects.iter().find(|o| {
                o["handle"].as_str().and_then(|s| self.handles.0.get(s)) == Some(&handle)
            })?;
            let ops = number(&c["ops"])?;
            let pose = geometry::<6>(&c["pose"])?;
            if !seen.insert(handle)
                || evidence(o)
                || number(&c["generation"]) != number(&o["generation"])
                || !matches!(ops, 1 | 2 | 3 | 8)
                || number(&c["palette"]) != Some(0)
                || (ops & 1 == 0 && pose != IDENTITY)
            {
                return None;
            }
            check_pose(geometry(&o["bounds"])?, pose)?;
            if ops != 8 {
                next.insert(id(&o["handle"])?.to_owned(), c.clone());
            }
        }
        self.redraw = batch["redraw"].as_bool()?;
        // An idle response to a release ends per-picture work. Late replies
        // still arrive via the independent request queue.
        if self.released && !self.redraw && next.is_empty() {
            self.tracked = None;
        }
        self.overrides = next;
        Some(())
    }
}
