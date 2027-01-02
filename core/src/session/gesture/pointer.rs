use super::{id, json, number, point, ActualPoses, HostGestures, Outcomes, Point, Value, LIMIT};

#[derive(Default)]
pub(super) struct Pointers {
    focus: Option<Focus>,
    held: Option<Press>,
    scroll: Option<Scroll>,
    // A contact consumed by B must not finish as a C click after cancellation.
    ignored: Vec<u32>,
    // The last `gestures` of the host; none until it sent one.
    pub(super) host: Option<HostGestures>,
}

struct Focus {
    handle: String,
    armed: Option<u32>,
}

struct Press {
    pointer: u32,
    handle: String,
    generation: u32,
    start: u32,
    local_grab: Point,
    // Keep an offscreen ordinary grab for a later drag start.
    ordinary_grab: Option<(Point, Point)>,
    logical: Point,
    grab: Point,
    original: Point,
    at: Point,
    mapped: Point,
    focused: bool,
    mouse: bool,
    can_peek: bool,
    peeking: bool,
    dragging: bool,
    // Travelled more than 8 logical pixels at some time.
    moved: bool,
    transfer: Option<Transfer>,
}

// Only a press on an opted-in source can become a held-only drag.
// Neither a receiver generation nor a host handle proves continuity alone.
struct Transfer {
    id: String,
    group: String,
    presentation: Point,
    press_token: Option<u32>,
    request: Option<u32>,
    phase: Phase,
}

enum Phase {
    Source,
    Waiting(Value),
    Held,
}

impl Transfer {
    fn source(item: &Value, event: &Value) -> Option<Self> {
        let drag = item.get("drag")?;
        (drag["held"] == false).then_some(())?;
        let presentation = point(&event["presentation"])?;
        inside(point(&event["at"])?, presentation).then_some(())?;
        Some(Self {
            id: id(&drag["id"])?.into(),
            group: id(&item["group"])?.into(),
            presentation,
            press_token: None,
            request: None,
            phase: Phase::Source,
        })
    }

    fn matches(&self, item: &Value, held: bool) -> bool {
        item["group"] == self.group && item["drag"]["id"] == self.id && item["drag"]["held"] == held
    }
}

fn inside(at: Point, size: Point) -> bool {
    (0.0..size[0]).contains(&at[0]) && (0.0..size[1]).contains(&at[1])
}

impl Press {
    fn record(&self, state: &mut Outcomes, kind: u32, sent: bool) {
        if self
            .transfer
            .as_ref()
            .is_some_and(|t| matches!(t.phase, Phase::Waiting(_)))
        {
            // No prediction or release evidence belongs to an unbound layout.
            return;
        }
        if let Some(p) = &mut state.prediction {
            let flags = self.mouse as u32
                | (self.focused as u32) << 1
                | (self.peeking as u32) << 2
                | (self.dragging as u32) << 3;
            let (drawn, mapped) = if kind == 1 {
                (self.at, self.grab)
            } else if kind == 3 {
                (self.original, self.grab)
            } else {
                (self.at, self.mapped)
            };
            p.sample(
                state.gesture,
                self.pointer,
                kind,
                sent.then_some(state.token),
                &self.handle,
                self.generation,
                drawn,
                mapped,
                flags,
            );
        }
    }

    fn reanchor(&self, state: &mut Outcomes, bounds: &Value) -> bool {
        if state
            .prediction
            .as_mut()
            .is_some_and(|p| p.reanchor(bounds))
        {
            // Preserve the last checked contact and original mapped grab.
            // This local down never synthesizes a wire press.
            self.record(state, 1, false);
            return true;
        }
        false
    }

    // Every wire action of a press leaves here. A marked touch says that this
    // service decided it, and a release after kind 7 says it was cancelled.
    fn send(
        &self,
        state: &mut Outcomes,
        effects: &mut Vec<Value>,
        edge: &'static str,
        mut action: Value,
        kind: u32,
    ) {
        if state.marks && !self.mouse {
            action["pointer"] = "touchGesture".into();
            if kind == 7 {
                action["cancelled"] = true.into();
            }
        }
        state.input(effects, &self.handle, self.generation, edge, action);
        self.record(state, kind, true);
    }

    fn button(&mut self, state: &mut Outcomes, effects: &mut Vec<Value>, kind: u32) {
        let pressed = kind == 3;
        let [x, y] = if pressed { self.grab } else { self.mapped };
        self.send(
            state,
            effects,
            if pressed { "press" } else { "release" },
            json!({"kind":"button","button":"left","pressed":pressed,"x":x,"y":y}),
            kind,
        );
        if pressed {
            if let Some(t) = &mut self.transfer {
                t.press_token = Some(state.token);
            }
        }
    }
    fn hover(&self, state: &mut Outcomes, effects: &mut Vec<Value>, kind: u32) {
        let [x, y] = self.mapped;
        self.send(
            state,
            effects,
            "motion",
            json!({"kind":"move","x":x,"y":y}),
            kind,
        );
    }

    // What a captured touch is over once it needs no hit: its own target, under
    // an `at` inside the presentation. Off a hit it keeps its mapped place.
    // The presentation may be missing only for an event with its own hit that
    // is no part of a drag, which hands `at` to the host.
    fn unhit<'a>(
        &self,
        event: &Value,
        objects: &'a [Value],
        at: Point,
        hit: Option<(&Value, Point)>,
        travels: bool,
    ) -> Option<(&'a Value, Point)> {
        let item = target(objects, &self.handle)
            .filter(|o| number(&o["generation"]) == Some(self.generation))?;
        let drags = self.dragging || travels && flags(item) & 8 != 0;
        match point(&event["presentation"]) {
            Some(size) if !inside(at, size) => return None,
            None if hit.is_none() || drags => return None,
            _ => {}
        }
        Some((item, hit.map_or(self.mapped, |(_, mapped)| mapped)))
    }

    fn deadline(&self) -> Option<u32> {
        (!self.mouse && !self.peeking && !self.dragging && self.can_peek)
            .then_some(self.start.saturating_add(100))
    }
}

fn distance(a: Point, b: Point) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1])
}

struct Scroll {
    pointers: [u32; 2],
    logical: [Point; 2],
    last_y: [f64; 2],
    active: bool,
    travel: f64,
}

impl Scroll {
    fn motion(
        &mut self,
        index: usize,
        logical: Point,
        at: Point,
        state: &mut Outcomes,
        effects: &mut Vec<Value>,
    ) {
        self.active |= distance(logical, self.logical[index]) >= 16.;
        self.travel += at[1] - self.last_y[index];
        self.last_y[index] = at[1];
        if self.active {
            // Bound work even on an implausibly large coordinate jump.
            let ticks = (self.travel / 56.).trunc().clamp(-64., 64.) as i32;
            self.travel %= 56.;
            for _ in 0..ticks.unsigned_abs() {
                state.input(
                    effects,
                    "",
                    0,
                    "wheel",
                    json!({"kind":"wheel","x":at[0],"y":at[1],"ticks":ticks.signum()}),
                );
            }
        }
    }
}

fn flags(o: &Value) -> u32 {
    number(&o["flags"]).unwrap_or_default()
}

fn target<'a>(objects: &'a [Value], handle: &str) -> Option<&'a Value> {
    objects
        .iter()
        .find(|o| o["handle"] == handle && flags(o) & 3 == 3)
}

fn transform(affine: &Value, [x, y]: Point) -> Option<Point> {
    let [a, b, c, d, e, f] = super::geometry::<6>(affine)?.map(f64::from);
    Some([a * x + c * y + e, b * x + d * y + f])
}

// Match the receiver's binary32 delta composition with the applied host
// pose, then invert the effective drawn pose exactly as its picker does.
fn map_drawn(
    pose: [f32; 6],
    drawn: [f32; 6],
    actual: [f32; 6],
    at: Point,
) -> Option<(Point, Point)> {
    fn xform([a, b, c, d, e, f]: [f32; 6], [x, y]: [f32; 2]) -> [f32; 2] {
        [(a * x + c * y) + e, (b * x + d * y) + f]
    }
    fn inverse([a, b, c, d, e, f]: [f32; 6]) -> [f32; 6] {
        let idet = 1.0f32 / (a * d - b * c);
        let (a, b, c, d) = (d * idet, b * -idet, c * -idet, a * idet);
        [a, b, c, d, a * -e + c * -f, b * -e + d * -f]
    }
    fn mul([a, b, c, d, e, f]: [f32; 6], [g, h, i, j, k, l]: [f32; 6]) -> [f32; 6] {
        [
            a * g + c * h,
            b * g + d * h,
            a * i + c * j,
            b * i + d * j,
            (a * k + c * l) + e,
            (b * k + d * l) + f,
        ]
    }
    let delta = if pose == drawn {
        [1., 0., 0., 1., 0., 0.]
    } else {
        mul(drawn, inverse(pose))
    };
    let local = xform(inverse(mul(delta, actual)), at.map(|v| v as f32));
    let mapped = xform(actual, local);
    local
        .iter()
        .chain(&mapped)
        .all(|n| n.is_finite())
        .then_some((local.map(f64::from), mapped.map(f64::from)))
}

fn inside_bounds(item: &Value, local: Point) -> bool {
    super::geometry::<4>(&item["bounds"]).is_some_and(|[x, y, w, h]| {
        (x..x + w).contains(&(local[0] as f32)) && (y..y + h).contains(&(local[1] as f32))
    })
}

fn predicted_pose(state: &Outcomes, item: &Value) -> bool {
    state
        .prediction
        .as_ref()
        .and_then(|p| p.overrides.get(item["handle"].as_str()?))
        .is_some_and(|command| number(&command["ops"]).is_some_and(|ops| ops & 1 != 0))
}

// A captured pointer can leave its local bounds, but must still map through
// the displayed pose of the latched, enabled target.
fn hit<'a>(
    event: &Value,
    objects: &'a [Value],
    at: Point,
    held: Option<&Press>,
) -> Option<(&'a Value, Point)> {
    let pick = &event["hit"];
    let handle = id(&pick["handle"])?;
    let item = target(objects, handle)?;
    let mapped = point(&pick["mapped"])?;
    let local = point(&pick["local"])?;
    if distance(point(&pick["drawn"])?, at) > 0.125 {
        return None;
    }
    if let Some(press) = held {
        if press.handle != handle || Some(press.generation) != number(&item["generation"]) {
            return None;
        }
    } else if !inside_bounds(item, local) {
        return None;
    }
    // The receiver maps in binary32. Permit subpixel rounding, never a
    // point sampled against a stale lift or a different host transform.
    if distance(mapped, transform(&item["pose"], local)?) > 0.125
        || distance(at, transform(&item["drawn"], local)?) > 0.125
    {
        return None;
    }
    Some((item, mapped))
}

pub(super) fn matches_root(row: &Value, other: &Value) -> bool {
    row["root"] == other["root"]
        && row["instanceId"] == other["instanceId"]
        && number(&row["itemGeneration"]) == number(&other["itemGeneration"])
}

impl Pointers {
    pub fn at_rest(&self) -> bool {
        self.held.is_none() && self.scroll.is_none()
    }

    pub fn sent(&mut self, event: &Value) {
        if let Some(t) = self.held.as_mut().and_then(|p| p.transfer.as_mut()) {
            if t.press_token.is_some() && t.press_token == number(&event["token"]) {
                t.press_token = None;
                t.request = number(&event["requestId"]);
            }
        }
    }

    pub fn refused_press(&self, event: &Value) -> bool {
        self.held
            .as_ref()
            .and_then(|p| p.transfer.as_ref())
            .is_some_and(|t| {
                t.request.is_some()
                    && t.request == number(&event["requestId"])
                    && event["outcome"] != "ok"
            })
    }

    // The caller has established complete, unique roots with no regressions.
    // Only the pressed root may have advanced. Retain no drawing authority.
    pub fn suspend(&mut self, bindings: &[Value], roots: &Value) -> bool {
        let Some(p) = self.held.as_mut().filter(|p| p.dragging) else {
            return false;
        };
        let Some(t) = p
            .transfer
            .as_mut()
            .filter(|t| matches!(t.phase, Phase::Source) && t.request.is_some())
        else {
            return false;
        };
        let mut watch = None;
        for row in roots.as_array().unwrap() {
            let old = bindings
                .iter()
                .find(|b| b["instanceId"] == row["instanceId"])
                .unwrap();
            if number(&old["itemGeneration"]) != number(&row["itemGeneration"]) {
                if old["handle"] != p.handle || number(&old["generation"]) != Some(p.generation) {
                    return false;
                }
                watch = Some(row.clone());
            }
        }
        let Some(row) = watch else {
            return false;
        };
        t.phase = Phase::Waiting(row);
        self.focus = None;
        true
    }

    pub fn watch(&self) -> Option<&Value> {
        match &self.held.as_ref()?.transfer.as_ref()?.phase {
            Phase::Waiting(row) => Some(row),
            _ => None,
        }
    }

    pub fn resume(&mut self, objects: &[Value], bindings: &[Value]) -> bool {
        let Some(p) = self.held.as_mut() else {
            return false;
        };
        let Some(t) = p.transfer.as_mut() else {
            return false;
        };
        let Phase::Waiting(row) = &t.phase else {
            return false;
        };
        let Some((item, binding)) = objects
            .iter()
            .zip(bindings)
            .find(|(o, _)| o["handle"] == p.handle)
        else {
            return false;
        };
        let Some(generation) = number(&item["generation"]).filter(|g| *g > p.generation) else {
            return false;
        };
        if !t.matches(item, true) || !matches_root(row, binding) {
            return false;
        }
        p.generation = generation;
        t.phase = Phase::Held;
        true
    }

    pub fn eligible(&self, objects: &[Value]) -> bool {
        self.held.as_ref().is_none_or(|p| {
            if let Some(t) = &p.transfer {
                let Some(item) = objects.iter().find(|o| o["handle"] == p.handle) else {
                    return false;
                };
                if matches!(t.phase, Phase::Held) {
                    return number(&item["generation"]) == Some(p.generation)
                        && t.matches(item, true);
                }
                if !t.matches(item, false) {
                    return false;
                }
            }
            target(objects, &p.handle).is_some_and(|o| {
                number(&o["generation"]) == Some(p.generation)
                    && (!p.dragging || flags(o) & 8 != 0)
                    // Travel can disarm the timer without ending an existing
                    // lift on a target that does not permit dragging.
                    && (!(p.can_peek || p.peeking) || flags(o) & 4 != 0)
            })
        }) && self
            .focus
            .as_ref()
            .is_none_or(|f| target(objects, &f.handle).is_some())
    }

    pub fn deadline(&self) -> Option<u32> {
        self.held.as_ref().and_then(Press::deadline)
    }

    pub fn capture(&self) -> Value {
        self.held.as_ref().map_or(
            Value::Null,
            |p| json!({"pointer":p.pointer,"handle":p.handle,"generation":p.generation}),
        )
    }

    pub fn motion<'a>(&self, objects: &'a [Value]) -> Option<(&'a Value, Point)> {
        if let Some(held) = self.held.as_ref().filter(|p| p.dragging || p.peeking) {
            let item = target(objects, &held.handle)?;
            let mut shift = match self.host {
                None => point(&item["lift"])?,
                Some(host) => {
                    // The host lifts only for touch.
                    let up = match (held.dragging, held.mouse) {
                        (false, _) => host.peek_lift,
                        (true, false) => host.drag_lift,
                        (true, true) => 0.,
                    };
                    [0., -up]
                }
            };
            if held.dragging {
                // A later host picture may already contain part of the drag.
                // Keep the original local grab under the same fingertip.
                let grab = transform(&item["pose"], held.local_grab)?;
                for (i, dx) in shift.iter_mut().enumerate() {
                    *dx += held.at[i] - grab[i];
                }
            }
            return Some((item, shift));
        }
        let item = target(objects, &self.focus.as_ref()?.handle)?;
        let shift = point(&item["focus"])?;
        (shift != [0., 0.]).then_some((item, shift))
    }

    fn ignore(&mut self, pointer: u32) {
        if !self.ignored.contains(&pointer) && self.ignored.len() < LIMIT {
            self.ignored.push(pointer);
        }
    }

    pub fn cancel(&mut self, state: &mut Outcomes, effects: &mut Vec<Value>) {
        if let Some(mut p) = self.held.take() {
            if p.dragging || p.mouse {
                p.button(state, effects, 7);
            } else {
                p.record(state, 7, false);
            }
            self.ignore(p.pointer);
            effects.push(json!({"type":"releasePointer","pointer":p.pointer}));
        }
        if let Some(scroll) = self.scroll.take() {
            for pointer in scroll.pointers {
                self.ignore(pointer);
                effects.push(json!({"type":"releasePointer","pointer":pointer}));
            }
        }
        self.focus = None;
        state.clear();
    }

    fn peek(&mut self, now: u32, state: &mut Outcomes, effects: &mut Vec<Value>) {
        if let Some(held) = self
            .held
            .as_mut()
            .filter(|p| p.deadline().is_some_and(|t| now >= t))
        {
            held.peeking = true;
            held.hover(state, effects, 2);
            self.focus = Some(Focus {
                handle: held.handle.clone(),
                armed: None,
            });
        }
    }

    fn ordinary_pick(
        &self,
        item: &Value,
        grants: &[Value],
        actual_poses: &ActualPoses,
        at: Point,
    ) -> Option<(Point, Point)> {
        let index = grants
            .iter()
            .position(|grant| grant["handle"] == item["handle"])?;
        let item = &grants[index];
        let pose = super::geometry::<6>(&item["pose"])?;
        let (drawn, _) = super::ordinary_pose(item, grants, self.motion(grants))?;
        let actual = actual_poses
            .iter()
            .find_map(|(i, pose)| (*i == index).then_some(*pose))
            .unwrap_or(pose);
        map_drawn(pose, super::geometry::<6>(&drawn)?, actual, at)
    }

    pub fn event(
        &mut self,
        event: &Value,
        now: u32,
        config: &Value,
        objects: &[Value],
        grants: &[Value],
        actual_poses: &ActualPoses,
        state: &mut Outcomes,
        effects: &mut Vec<Value>,
    ) -> Result<bool, &'static str> {
        let kind = event["type"].as_str().ok_or("invalid_input")?;
        if kind == "tick" {
            self.peek(now, state, effects);
            return Ok(false);
        }
        if !matches!(kind, "down" | "move" | "up") {
            return Err("invalid_input");
        }
        let pointer = number(&event["pointer"])
            .filter(|n| *n > 0)
            .ok_or("invalid_input")?;
        let mouse = match event["device"].as_str() {
            Some("mouse") => true,
            Some("touch") => false,
            _ => return Err("invalid_input"),
        };
        if self.ignored.contains(&pointer) {
            if kind != "move" {
                self.ignored.retain(|id| *id != pointer);
            }
            if kind != "down" {
                return Ok(true);
            }
        }
        let at = point(&event["at"]);
        let logical = point(&event["logical"]);
        if let Some(scroll) = &mut self.scroll {
            if let Some(i) = scroll.pointers.iter().position(|id| *id == pointer) {
                if let (Some(at), Some(logical)) = (at, logical) {
                    if kind == "move" {
                        scroll.motion(i, logical, at, state, effects);
                        return Ok(true);
                    }
                }
                self.cancel(state, effects);
            } else if kind == "down" {
                self.ignore(pointer)
            }
            return Ok(true);
        }
        if let Some(p) = &self.held {
            if p.pointer != pointer {
                if kind == "down" {
                    if p.mouse || p.dragging || mouse {
                        self.ignore(pointer);
                    } else if let (true, Some(at), Some(logical)) =
                        (config["scroll"] == true, at, logical)
                    {
                        self.scroll = Some(Scroll {
                            pointers: [p.pointer, pointer],
                            logical: [p.logical, logical],
                            last_y: [p.at[1], at[1]],
                            active: false,
                            travel: 0.,
                        });
                        p.record(state, 7, false);
                        self.held = None;
                        self.focus = None;
                        state.clear();
                        effects.push(json!({"type":"capture","pointer":pointer}));
                    } else {
                        self.cancel(state, effects);
                        self.ignore(pointer);
                    }
                }
                return Ok(true);
            }
            if kind == "down" {
                return Ok(true);
            }
        }
        if let Some(p) = self.held.as_mut() {
            if let Some(t) = p
                .transfer
                .as_mut()
                .filter(|t| !matches!(t.phase, Phase::Source))
            {
                let valid = mouse == p.mouse
                    && point(&event["presentation"]) == Some(t.presentation)
                    && logical.is_some()
                    && at.is_some_and(|xy| inside(xy, t.presentation))
                    && (event["hit"].is_null()
                        || event["hit"].as_object().is_some_and(|h| h.is_empty()));
                if !valid || matches!(t.phase, Phase::Waiting(_)) && kind == "up" {
                    self.cancel(state, effects);
                    return Ok(true);
                }
                if !matches!(t.phase, Phase::Held) {
                    // Preserve physical ownership, without replaying these moves.
                    return Ok(true);
                }
                let start = kind == "move" && p.reanchor(state, &event["bounds"]);
                p.at = at.unwrap();
                p.mapped = p.at;
                if kind == "move" {
                    p.hover(state, effects, if start { 4 } else { 5 });
                } else {
                    p.button(state, effects, 6);
                    effects.push(json!({"type":"releasePointer","pointer":pointer}));
                    self.held = None;
                }
                return Ok(true);
            }
        }
        // With `gestures` a lift is only drawn. Once a captured touch peeks or
        // travels, the lifted pose no longer decides whether it holds on. A hold
        // past its peek time is a peek also before the tick.
        let free = self.host.is_some()
            && !mouse
            && self.held.as_ref().is_some_and(|p| {
                !p.mouse
                    && (p.peeking
                        || p.moved
                        || p.deadline().is_some_and(|t| now >= t)
                        || logical.is_some_and(|xy| distance(xy, p.logical) > 8.))
            });
        let own = at.and_then(|at| {
            let (item, mut mapped) = hit(event, objects, at, self.held.as_ref())?;
            // Shells preserve the raw receiver hit for a predicted, captured
            // touch even if its mapped point is outside the presentation.
            if self.held.as_ref().is_some_and(|p| !p.mouse && !mouse) && state.prediction.is_some()
            {
                if predicted_pose(state, item) {
                    // The displayed hit is valid; recover B's point even before drag starts.
                    mapped = self.ordinary_pick(item, grants, actual_poses, at)?.1;
                    if !inside(mapped, point(&event["presentation"])?) {
                        return None;
                    }
                } else if point(&event["presentation"]).is_some_and(|size| !inside(mapped, size)) {
                    return None;
                }
            }
            Some((item, mapped))
        });
        let Some((at, logical, (item, mapped))) = at.zip(logical).and_then(|(at, logical)| {
            match &self.held {
                Some(p) if free => {
                    let travels = config["drag"] == true && distance(logical, p.logical) > 8.;
                    p.unhit(event, objects, at, own, travels)
                }
                _ => own,
            }
            .map(|h| (at, logical, h))
        }) else {
            if self.held.is_some() {
                self.cancel(state, effects);
                return Ok(true);
            }
            if kind == "down" || mouse {
                self.focus = None;
            }
            if kind == "down" && event["hit"].get("handle").is_some() {
                // Never turn a stale claimed press into a raw C click.
                self.ignore(pointer);
                return Ok(true);
            }
            return Ok(false);
        };
        if self.held.is_none() {
            let handle = id(&item["handle"]).unwrap();
            let generation = number(&item["generation"]).unwrap();
            if kind == "move" && mouse {
                self.focus = Some(Focus {
                    handle: handle.into(),
                    armed: None,
                });
                state.input(
                    effects,
                    handle,
                    generation,
                    "motion",
                    json!({"kind":"move","x":mapped[0],"y":mapped[1]}),
                );
                return Ok(true);
            }
            if kind != "down" {
                return Ok(false);
            }
            let ordinary_grab = if !mouse && predicted_pose(state, item) {
                self.ordinary_pick(item, grants, actual_poses, at)
                    .filter(|(local, _)| inside_bounds(item, *local))
            } else {
                None
            };
            let (local_grab, mapped, ordinary_grab) = match ordinary_grab {
                Some((local, grab))
                    if point(&event["presentation"]).is_some_and(|size| inside(grab, size)) =>
                {
                    (local, grab, None)
                }
                _ => (
                    point(&event["hit"]["local"]).unwrap(),
                    mapped,
                    ordinary_grab,
                ),
            };
            let focused = self.focus.as_ref().is_some_and(|f| f.handle == handle);
            if !focused {
                self.focus = None;
            }
            let mut press = Press {
                pointer,
                handle: handle.into(),
                generation,
                start: now,
                local_grab,
                ordinary_grab,
                logical,
                grab: mapped,
                original: at,
                at,
                mapped,
                focused,
                mouse,
                can_peek: config["peek"] == true && flags(item) & 4 != 0,
                peeking: false,
                dragging: false,
                moved: false,
                transfer: grants
                    .iter()
                    .find(|o| o["handle"] == handle)
                    .and_then(|o| Transfer::source(o, event)),
            };
            state.begin();
            press.record(state, 1, false);
            effects.push(json!({"type":"capture","pointer":pointer}));
            if mouse {
                press.button(state, effects, 3);
            }
            self.held = Some(press);
            return Ok(true);
        }
        let mut p = self.held.take().unwrap();
        let travelled = distance(logical, p.logical) > 8.;
        let started = !p.dragging;
        p.moved |= travelled;
        if travelled && !p.dragging {
            p.can_peek = false;
            if config["drag"] == true && flags(item) & 8 != 0 {
                if let Some((local, grab)) = p.ordinary_grab.take() {
                    if point(&event["presentation"]).is_none_or(|size| !inside(grab, size)) {
                        // The ordinary down would not have sent a host press.
                        self.held = Some(p);
                        self.cancel(state, effects);
                        return Ok(true);
                    }
                    p.local_grab = local;
                    p.grab = grab;
                }
                p.dragging = true;
                p.peeking = false;
                self.focus = None;
            }
        }
        let reanchored = kind == "move" && p.dragging && p.reanchor(state, &event["bounds"]);
        p.at = at;
        // The host gets the finger's place, not the place under the lifted pose.
        p.mapped = if free && p.dragging { at } else { mapped };
        if started && p.dragging && !p.mouse {
            p.button(state, effects, 3);
        }
        if kind == "move" {
            if p.dragging || p.mouse {
                p.hover(
                    state,
                    effects,
                    if p.dragging {
                        if started || reanchored {
                            4
                        } else {
                            5
                        }
                    } else {
                        2
                    },
                );
            }
            self.held = Some(p);
            self.peek(now, state, effects);
            return Ok(true);
        }
        effects.push(json!({"type":"releasePointer","pointer":pointer}));
        if p.dragging || p.mouse {
            p.button(state, effects, 6);
        } else if p.peeking || p.deadline().is_some_and(|t| now >= t) {
            // A release can reach us before the timer callback at 100 ms.
            if !p.peeking {
                p.hover(state, effects, 2);
            }
            p.record(state, 6, false);
            if self.host.is_some_and(|h| h.release_clears_focus) {
                self.focus = None;
                // Nothing is under the middle for the host to keep hovering.
                if let Some([w, h]) = point(&event["presentation"]) {
                    let mut action = json!({"kind":"move","x":w / 2.,"y":h / 2.});
                    if state.marks {
                        action["pointer"] = "touchGesture".into();
                    }
                    state.input(effects, "", 0, "motion", action);
                }
            } else {
                self.focus = Some(Focus {
                    handle: p.handle,
                    armed: None,
                });
            }
        } else if !travelled && own.is_some() {
            // Only a release with its own hit is a tap: a kept mapped place can
            // be on another target.
            if !p.focused && self.host.is_some_and(|h| h.one_tap_acts) {
                // One tap acts: move, press and release, all at one place.
                p.original = p.at;
                p.grab = p.mapped;
                p.hover(state, effects, 2);
                p.button(state, effects, 3);
                p.button(state, effects, 6);
                self.focus = None;
            } else if !p.focused {
                p.hover(state, effects, 2);
                p.record(state, 6, false);
                self.focus = Some(Focus {
                    handle: p.handle,
                    armed: Some(now),
                });
            } else if self
                .focus
                .as_ref()
                .and_then(|f| f.armed)
                .is_none_or(|t| now - t >= 200)
            {
                p.button(state, effects, 3);
                p.button(state, effects, 6);
                self.focus = None;
            } else {
                p.record(state, 6, false);
            }
        } else {
            p.record(state, 6, false);
        }
        Ok(true)
    }
}
