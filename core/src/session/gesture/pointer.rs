use super::{id, json, number, point, Outcomes, Point, Value, LIMIT};

#[derive(Default)]
pub(super) struct Pointers {
    focus: Option<Focus>,
    held: Option<Press>,
    scroll: Option<Scroll>,
    // A contact consumed by B must not finish as a C click after cancellation.
    ignored: Vec<u32>,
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
}

impl Press {
    fn record(&self, state: &mut Outcomes, kind: u32, sent: bool) {
        if let Some(p) = &mut state.prediction {
            let flags = self.mouse as u32
                | (self.focused as u32) << 1
                | (self.peeking as u32) << 2
                | (self.dragging as u32) << 3;
            let (drawn, mapped) = if kind == 3 {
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

    fn button(&self, state: &mut Outcomes, effects: &mut Vec<Value>, kind: u32) {
        let pressed = kind == 3;
        let [x, y] = if pressed { self.grab } else { self.mapped };
        state.input(
            effects,
            &self.handle,
            self.generation,
            if pressed { "press" } else { "release" },
            json!({"kind":"button","button":"left","pressed":pressed,"x":x,"y":y}),
        );
        self.record(state, kind, true);
    }
    fn hover(&self, state: &mut Outcomes, effects: &mut Vec<Value>, kind: u32) {
        let [x, y] = self.mapped;
        state.input(
            effects,
            &self.handle,
            self.generation,
            "motion",
            json!({"kind":"move","x":x,"y":y}),
        );
        self.record(state, kind, true);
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
    } else {
        let [x, y, w, h] = super::geometry::<4>(&item["bounds"])?;
        if !(x..x + w).contains(&(local[0] as f32)) || !(y..y + h).contains(&(local[1] as f32)) {
            return None;
        }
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

impl Pointers {
    pub fn eligible(&self, objects: &[Value]) -> bool {
        self.held.as_ref().is_none_or(|p| {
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
            let mut shift = point(&item["lift"])?;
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
        if let Some(p) = self.held.take() {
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

    pub fn event(
        &mut self,
        event: &Value,
        now: u32,
        config: &Value,
        objects: &[Value],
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
        let Some((at, logical, (item, mapped))) = at.zip(logical).and_then(|(at, logical)| {
            hit(event, objects, at, self.held.as_ref()).map(|h| (at, logical, h))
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
            let focused = self.focus.as_ref().is_some_and(|f| f.handle == handle);
            if !focused {
                self.focus = None;
            }
            let press = Press {
                pointer,
                handle: handle.into(),
                generation,
                start: now,
                local_grab: point(&event["hit"]["local"]).unwrap(),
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
        p.at = at;
        p.mapped = mapped;
        let travelled = distance(logical, p.logical) > 8.;
        let started = !p.dragging;
        if travelled && !p.dragging {
            p.can_peek = false;
            if config["drag"] == true && flags(item) & 8 != 0 {
                p.dragging = true;
                p.peeking = false;
                self.focus = None;
                if !p.mouse {
                    p.button(state, effects, 3);
                }
            }
        }
        if kind == "move" {
            if p.dragging || p.mouse {
                p.hover(
                    state,
                    effects,
                    if p.dragging {
                        if started {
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
            self.focus = Some(Focus {
                handle: p.handle,
                armed: None,
            });
        } else if !travelled {
            if !p.focused {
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
