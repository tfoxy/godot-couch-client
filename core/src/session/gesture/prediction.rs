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

// Validated numeric fields can have different JSON spellings for the same
// value. Preserve their sign bits, and compare all other fields exactly.
fn same_number(a: &Value, b: &Value) -> bool {
    a.as_f64().unwrap().to_bits() == b.as_f64().unwrap().to_bits()
}

pub(super) fn same_objects(left: &[Value], right: &[Value]) -> bool {
    left.len() == right.len()
        && left.iter().zip(right).all(|(a, b)| {
            let a = a.as_object().unwrap();
            let b = b.as_object().unwrap();
            a.len() == b.len()
                && a.iter().all(|(key, x)| {
                    let Some(y) = b.get(key) else { return false };
                    match (x, y) {
                        (Value::Number(_), Value::Number(_)) => same_number(x, y),
                        (Value::Array(xs), Value::Array(ys)) => {
                            xs.len() == ys.len()
                                && xs.iter().zip(ys).all(|(x, y)| same_number(x, y))
                        }
                        _ => x == y,
                    }
                })
        })
}

// Retain the host table separately from local drawn poses. Only the latter
// may change without making a queued sample belong to a different segment.
struct Table {
    objects: Vec<Value>,
    bindings: Vec<Value>,
    rectangles: Vec<[f32; 4]>,
    drawn: Vec<[f32; 6]>,
}

impl Table {
    fn matches(&self, other: &Self) -> bool {
        same_objects(&self.objects, &other.objects)
            && self.bindings == other.bindings
            && self
                .rectangles
                .iter()
                .map(|r| r.map(f32::to_bits))
                .eq(other.rectangles.iter().map(|r| r.map(f32::to_bits)))
    }
}

struct Segment {
    table: Table,
    picture: (u32, u32),
    time: u32,
    events: Vec<Sample>,
}

#[derive(Default)]
pub(super) struct Prediction {
    pub now: u32,
    pub failure: Option<&'static str>,
    pub displayed: Option<(u32, u32)>,
    pub restore: bool,
    anchored: bool,
    reanchors: u8,
    blocked: bool,
    submitted: bool,
    presentation: [u32; 2],
    segments: Vec<Segment>,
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
    pub last_picture: Option<(u32, u32)>,
    current: Option<Value>,
    redraw: bool,
    pub overrides: BTreeMap<String, Value>,
    // The host's `dragLift`, which stands for the lift of every lifting row.
    pub drag_lift: Option<f32>,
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
        self.retire(false);
        self.clear_grants();
    }

    // Discard only prediction evidence. The current grants are still needed
    // to verify the next anchor, and physical input belongs to B.
    fn retire(&mut self, backlog: bool) {
        let layout = if self.submitted {
            let Some(layout) = self.next_layout() else {
                self.failure.get_or_insert("limit");
                return;
            };
            layout
        } else {
            self.layout
        };
        *self = Self {
            presentation: self.presentation,
            layout,
            now: self.now,
            displayed: self.displayed,
            call: self.call,
            objects: std::mem::take(&mut self.objects),
            bindings: std::mem::take(&mut self.bindings),
            reanchors: self.reanchors,
            blocked: self.blocked || backlog,
            restore: self.restore || !self.overrides.is_empty(),
            failure: self.failure,
            ..Self::default()
        };
    }

    pub fn problem(&mut self, reason: &'static str) {
        match reason {
            "backlog" => self.retire(true),
            "dictionary" => self.retire(false),
            _ => {
                self.failure.get_or_insert(reason);
            }
        }
    }

    pub fn ready(&mut self) {
        self.blocked = false;
    }

    pub fn begin(&mut self) {
        self.reanchors = 0;
        self.anchored = !self.blocked;
    }

    // A valid held move can seed a new layout without a new host press.
    pub fn reanchor(&mut self, bounds: &Value) -> bool {
        if self.anchored
            || self.blocked
            || self.reanchors == 4
            || self.failure.is_some()
            || self.rectangles(bounds).is_none()
        {
            return false;
        }
        self.reanchors += 1;
        self.anchored = true;
        true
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
        if !self.anchored || self.failure.is_some() {
            return;
        }
        self.invalidate();
        if self.samples().count() == LIMIT {
            self.retire(true);
            return;
        }
        let Some(h) = self.handles.alias(handle) else {
            self.retire(false);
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
        let sample = Sample {
            token,
            words: [
                gesture, pointer, kind, 0, h, generation, self.now, x, y, u, v, flags,
            ],
        };
        // Focus and cancellation have no rectangle dependency. Attach them
        // in order to the open segment, or to the next captured table.
        if !self.needs_bounds {
            if let Some(open) = self.segments.last_mut() {
                open.time = self.now;
                open.events.push(sample);
                return;
            }
        }
        self.events.push(sample);
    }

    fn samples(&self) -> impl Iterator<Item = &Sample> {
        self.segments
            .iter()
            .flat_map(|s| &s.events)
            .chain(&self.events)
    }

    pub fn sent(&mut self, token: u32, request: u32) {
        let Some(sample) = self
            .segments
            .iter_mut()
            .flat_map(|s| &mut s.events)
            .chain(&mut self.events)
            .find(|s| s.token == Some(token))
        else {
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
            self.retire(true);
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
                self.retire(true);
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
        if !self.anchored || self.last_picture == Some((frame, sequence)) {
            return;
        }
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
            self.retire(false);
            return;
        };
        if self.unsent == LIMIT {
            self.retire(true);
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
        self.last_picture = Some((frame, sequence));
    }

    pub fn clear_grants(&mut self) {
        self.objects.clear();
        self.bindings.clear();
    }

    pub fn evidence_ids(&self) -> Vec<Value> {
        super::ids(&self.objects)
    }

    pub fn observe(&mut self, objects: Vec<Value>, bindings: Vec<Value>) {
        if !same_objects(&objects, &self.objects) || bindings != self.bindings {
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

    fn table(
        &self,
        objects: &[Value],
        bindings: &[Value],
        drawn: &[Value],
        rectangles: Vec<[f32; 4]>,
    ) -> Option<Table> {
        let count = objects.len() + self.objects.len();
        if count > LIMIT {
            return None;
        }
        let poses = objects
            .iter()
            .map(|o| {
                let row = drawn.iter().find(|r| r["handle"] == o["handle"])?;
                geometry::<6>(&row["drawn"])
            })
            .collect::<Option<Vec<_>>>()?;
        Some(Table {
            objects: objects.iter().chain(&self.objects).cloned().collect(),
            bindings: bindings.iter().chain(&self.bindings).cloned().collect(),
            rectangles,
            drawn: poses,
        })
    }

    // One ABI input has just one geometry table. Capture it alongside the
    // event, before publishing a new local pose.
    pub fn capture_geometry(
        &mut self,
        objects: &[Value],
        bindings: &[Value],
        drawn: &[Value],
        bounds: &Value,
    ) -> Result<(), &'static str> {
        if !std::mem::take(&mut self.needs_bounds) {
            return Ok(());
        }
        let Some(rects) = self.rectangles(bounds) else {
            self.retire(false);
            return Ok(());
        };
        let table = self
            .table(objects, bindings, drawn, rects)
            .ok_or("invariant")?;
        let picture = self.displayed.ok_or("invariant")?;
        let mut events = std::mem::take(&mut self.events);
        if self
            .segments
            .last()
            .is_some_and(|s| s.table.matches(&table))
        {
            let mut open = self.segments.pop().unwrap();
            open.events.append(&mut events);
            events = open.events;
        } else if self.segments.len() == 8 {
            return Err("backlog");
        }
        self.segments.push(Segment {
            table,
            picture,
            time: self.now,
            events,
        });
        Ok(())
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
    ) -> Result<Option<Value>, &'static str> {
        // A ready runner can have discarded a stale reply. No other actor
        // can take a snapshot, and there is no second pending call.
        if picture.is_none()
            || self.samples().any(|e| e.token.is_some())
            || (self.segments.is_empty()
                && self.events.is_empty()
                && self.replies.is_empty()
                && self.unsent == 0
                && !self.redraw)
        {
            return Ok(None);
        }
        let Some(rects) = self.rectangles(bounds) else {
            return Ok(None);
        };
        let table = self
            .table(objects, bindings, drawn, rects)
            .ok_or("invariant")?;
        let mut events = std::mem::take(&mut self.events);
        let mut segments = std::mem::take(&mut self.segments);
        if segments.last().is_some_and(|s| s.table.matches(&table)) {
            let mut open = segments.pop().unwrap();
            open.events.append(&mut events);
            events = open.events;
        }
        if segments.len() == 8 {
            return Err("backlog");
        }
        let mut replay = Vec::with_capacity(segments.len());
        let mut call = self.call;
        for segment in segments {
            call = call.checked_add(1).ok_or("limit")?;
            replay.push(self.encode(view, call, segment, false)?);
        }
        call = call.checked_add(1).ok_or("limit")?;
        let snapshot = self.encode(
            view,
            call,
            Segment {
                table,
                picture: picture.unwrap(),
                time: self.now,
                events,
            },
            true,
        )?;
        self.replies.clear();
        self.unsent = 0;
        self.redraw = false;
        self.submitted = true;
        self.call = call;
        let mut job = json!({"snapshot":snapshot});
        if !replay.is_empty() {
            job["replay"] = Value::Array(replay);
        }
        Ok(Some(job))
    }

    fn encode(
        &mut self,
        view: u32,
        call: u32,
        segment: Segment,
        live: bool,
    ) -> Result<Value, &'static str> {
        let Segment {
            table,
            picture: (frame, sequence),
            time,
            events,
        } = segment;
        let mut rects = table.rectangles.into_iter();
        let mut drawn = table.drawn.into_iter();
        let count = table.objects.len();
        let mut data = Vec::with_capacity(16 + 28 * count);
        data.extend([
            1,
            view,
            self.layout,
            call,
            sequence,
            frame,
            time,
            self.presentation[0],
            self.presentation[1],
            OPS | 16,
            count as u32,
            events.len() as u32,
            if live { self.replies.len() as u32 } else { 0 },
            if live { self.unsent as u32 } else { 0 },
            0,
            0,
        ]);
        let mut grants = Vec::with_capacity(count);
        for (o, b) in table.objects.iter().zip(&table.bindings) {
            let h = self
                .handles
                .alias(id(&o["handle"]).ok_or("invariant")?)
                .ok_or("dictionary")?;
            let parent = self.handles.optional(&o["parent"]).ok_or("dictionary")?;
            let root = self
                .roots
                .alias(id(&b["root"]).ok_or("invariant")?)
                .ok_or("dictionary")?;
            let group = self.groups.optional(&o["group"]).ok_or("dictionary")?;
            let readonly = evidence(o);
            let ops = if readonly { 0 } else { OPS };
            grants.push(json!({"handle":h,"generation":b["generation"],"parent":parent,"root":root,
                "instanceId":b["instanceId"],"visual":b["root"],"itemGeneration":b["itemGeneration"],"ops":ops}));
            data.extend([
                h,
                number(&o["generation"]).ok_or("invariant")?,
                parent,
                root,
                group,
                number(&o["order"]).ok_or("invariant")?,
                number(&o["flags"]).ok_or("invariant")?,
                number(&o["bits"]).ok_or("invariant")?,
            ]);
            let (rect, host, pose) = if readonly {
                (rects.next().ok_or("invariant")?, IDENTITY, IDENTITY)
            } else {
                (
                    geometry::<4>(&o["bounds"]).ok_or("invariant")?,
                    geometry::<6>(&o["pose"]).ok_or("invariant")?,
                    drawn.next().ok_or("invariant")?,
                )
            };
            data.extend(rect.map(f32::to_bits));
            data.extend(host.map(f32::to_bits));
            data.extend(pose.map(f32::to_bits));
            data.extend(
                geometry::<2>(&o["focus"])
                    .ok_or("invariant")?
                    .map(f32::to_bits),
            );
            let mut lift = geometry::<2>(&o["lift"]).ok_or("invariant")?;
            if let Some(up) = self.drag_lift.filter(|_| lift != [0., 0.]) {
                lift = [0., 0. - up];
            }
            data.extend(lift.map(f32::to_bits));
        }
        for sample in &events {
            data.extend(sample.words);
        }
        if live {
            for reply in &self.replies {
                data.extend(reply);
            }
            for row in self.history.iter().skip(self.history.len() - self.unsent) {
                data.extend(row);
            }
        }
        let mut input = String::with_capacity(data.len() * 8);
        const HEX: &[u8] = b"0123456789abcdef";
        for byte in data.into_iter().flat_map(u32::to_le_bytes) {
            input.push(HEX[(byte >> 4) as usize] as char);
            input.push(HEX[(byte & 15) as usize] as char);
        }
        if live {
            self.current = Some(
                json!({"viewGeneration":view,"layout":self.layout,"call":call,
                "sequence":sequence,"frame":frame,"bindings":grants}),
            );
        }
        Ok(json!({"input":input,"bindings":grants}))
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
