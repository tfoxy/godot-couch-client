use crate::{required, CoreResult};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::VecDeque;

const LATENCY_WINDOW_US: u64 = 30_000_000;
const FRAME_WINDOW_US: u64 = 2_000_000;
const PING_EXPIRY_US: u64 = 2_000_000;
const SAMPLE_CAPACITY: usize = 50;
const FRAME_CAPACITY: usize = 1024;
const PING_CAPACITY: usize = 16;

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum Basis {
    Presented,
    Drawn,
    Probe,
    Estimate,
}

impl Basis {
    fn parse(value: &Value) -> Result<Self, &'static str> {
        match value.as_str() {
            Some("presented") => Ok(Self::Presented),
            Some("drawn") => Ok(Self::Drawn),
            Some("probe") => Ok(Self::Probe),
            Some("estimate") => Ok(Self::Estimate),
            _ => Err("invalid_input"),
        }
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub(crate) enum State {
    Measuring,
    Ready,
    Good,
    Warn,
    Bad,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize)]
pub(crate) struct Metric {
    pub(crate) state: State,
    pub(crate) value: Option<f64>,
    pub(crate) p50: Option<f64>,
    pub(crate) p95: Option<f64>,
    pub(crate) n: usize,
    pub(crate) basis: Basis,
}

impl Metric {
    fn parse(value: &Value) -> Result<Self, &'static str> {
        let input = value.as_object().ok_or("invalid_input")?;
        let nullable_number = |key| {
            let value = required(input, key)?;
            if value.is_null() {
                Ok(None)
            } else {
                nonnegative_number(value).map(Some)
            }
        };
        Ok(Self {
            state: serde_json::from_value(required(input, "state")?.clone())
                .map_err(|_| "invalid_input")?,
            value: nullable_number("value")?,
            p50: nullable_number("p50")?,
            p95: nullable_number("p95")?,
            n: usize::try_from(unsigned(required(input, "n")?)?).map_err(|_| "invalid_input")?,
            basis: Basis::parse(required(input, "basis")?)?,
        })
    }

    fn valid_fps(self) -> bool {
        matches!(self.basis, Basis::Presented | Basis::Drawn)
            && self.n <= FRAME_CAPACITY
            && self.p50.is_none()
            && self.p95.is_none()
            && (self.state == State::Measuring) == self.value.is_none()
    }

    fn valid_latency(self) -> bool {
        self.n <= SAMPLE_CAPACITY
            && (self.state == State::Measuring) == (self.n < 3)
            && self.state != State::Ready
            && self.p50.is_some() == (self.n >= 3)
            && self.value == self.p50
            && self.p95.is_some() == (self.n >= 20)
            && self
                .p95
                .is_none_or(|p95| self.p50.is_some_and(|p50| p95 >= p50))
    }
}

#[derive(Debug, Deserialize, Serialize)]
pub(crate) struct Metrics {
    pub(crate) fps: Metric,
    pub(crate) network: Metric,
    pub(crate) game: Metric,
    pub(crate) input: Metric,
}

impl Metrics {
    /// Read the same metric shape emitted by a run's snapshot.
    pub(crate) fn parse(input: &Map<String, Value>) -> Result<Self, &'static str> {
        let metrics = Self {
            fps: Metric::parse(required(input, "fps")?)?,
            network: Metric::parse(required(input, "network")?)?,
            game: Metric::parse(required(input, "game")?)?,
            input: Metric::parse(required(input, "input")?)?,
        };
        if metrics.fps.valid_fps()
            && metrics.network.basis == Basis::Probe
            && metrics.game.basis == Basis::Probe
            && matches!(metrics.input.basis, Basis::Presented | Basis::Estimate)
            && [metrics.network, metrics.game, metrics.input]
                .into_iter()
                .all(Metric::valid_latency)
        {
            Ok(metrics)
        } else {
            Err("invalid_input")
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) struct Caps {
    pub(crate) minimum: Option<f64>,
}

impl Caps {
    pub(crate) fn parse(value: &Value) -> Result<Self, &'static str> {
        let caps = value.as_object().ok_or("invalid_input")?;
        let mut minimum: Option<f64> = None;
        for key in ["display", "client", "host"] {
            let value = required(caps, key)?;
            if !value.is_null() {
                let cap = nonnegative_number(value)?;
                if cap == 0.0 {
                    return Err("invalid_input");
                }
                minimum = Some(minimum.map_or(cap, |current| current.min(cap)));
            }
        }
        Ok(Self { minimum })
    }
}

#[derive(Clone, Copy)]
pub(crate) struct LatencyBounds {
    pub(crate) good: f64,
    pub(crate) warn: f64,
}

impl LatencyBounds {
    pub(crate) fn grade(self, value: f64) -> State {
        if value <= self.good {
            State::Good
        } else if value <= self.warn {
            State::Warn
        } else {
            State::Bad
        }
    }
}

pub(crate) const RTT_BOUNDS: LatencyBounds = LatencyBounds {
    good: 50.0,
    warn: 100.0,
};
pub(crate) const INPUT_BOUNDS: LatencyBounds = LatencyBounds {
    good: 100.0,
    warn: 200.0,
};

pub(crate) fn fps_good_bound(cap: f64) -> f64 {
    cap * 0.9
}

fn fps_grade(value: f64, cap: f64) -> State {
    if value >= fps_good_bound(cap) {
        State::Good
    } else if value >= cap * 0.7 {
        State::Warn
    } else {
        State::Bad
    }
}

/// Counts only retained metric storage, in entries rather than bytes.
/// Transient JSON and snapshot values are owned by the individual call.
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
pub struct Footprint {
    pub buffers: usize,
    pub retained: usize,
}

impl Footprint {
    fn add(self, other: Self) -> Self {
        Self {
            buffers: self.buffers + other.buffers,
            retained: self.retained + other.retained,
        }
    }
}

struct Timed<T> {
    t_us: u64,
    value: T,
}

/// A timestamp-ordered, fixed-capacity ring. Reports with equal timestamps
/// retain arrival order; even an out-of-order report cannot grow the ring.
struct Window<T, const CAPACITY: usize> {
    entries: VecDeque<Timed<T>>,
}

impl<T, const CAPACITY: usize> Window<T, CAPACITY> {
    fn new() -> Self {
        Self {
            entries: VecDeque::with_capacity(CAPACITY),
        }
    }

    fn prune(&mut self, cutoff: u64) {
        while self
            .entries
            .front()
            .is_some_and(|entry| entry.t_us < cutoff)
        {
            self.entries.pop_front();
        }
    }

    fn insert(&mut self, t_us: u64, value: T) {
        let mut index = self.entries.partition_point(|entry| entry.t_us <= t_us);
        if self.entries.len() == CAPACITY {
            if index == 0 {
                return;
            }
            self.entries.pop_front();
            index -= 1;
        }
        self.entries.insert(index, Timed { t_us, value });
    }

    fn footprint(&self) -> Footprint {
        Footprint {
            buffers: self.entries.capacity(),
            retained: self.entries.len(),
        }
    }
}

#[derive(Clone, Copy)]
struct Latency {
    ms: f64,
    order: u64,
}

type Samples = Window<Latency, SAMPLE_CAPACITY>;

fn latency_metric(
    samples: impl Iterator<Item = f64>,
    bounds: LatencyBounds,
    basis: Basis,
) -> Metric {
    let mut values = [0.0; SAMPLE_CAPACITY];
    let mut n = 0;
    for (slot, value) in values.iter_mut().zip(samples) {
        *slot = value;
        n += 1;
    }
    if n < 3 {
        return Metric {
            state: State::Measuring,
            value: None,
            p50: None,
            p95: None,
            n,
            basis,
        };
    }
    let values = &mut values[..n];
    values.sort_unstable_by(f64::total_cmp);
    let percentile = |p: usize| values[(p * n).div_ceil(100) - 1];
    let median = percentile(50);
    Metric {
        state: bounds.grade(median),
        value: Some(median),
        p50: Some(median),
        p95: (n >= 20).then(|| percentile(95)),
        n,
        basis,
    }
}

fn input_metric(presented: &Samples, estimate: &Samples) -> Metric {
    if presented.entries.len() >= 3 {
        return latency_metric(
            presented.entries.iter().map(|sample| sample.value.ms),
            INPUT_BOUNDS,
            Basis::Presented,
        );
    }
    // Both pools have already been pruned. Merge newest-first, using the
    // arrival sequence to break equal-timestamp ties across the two pools.
    let mut verified = presented.entries.iter().rev().peekable();
    let mut estimated = estimate.entries.iter().rev().peekable();
    let merged = std::iter::from_fn(|| match (verified.peek(), estimated.peek()) {
        (Some(a), Some(b)) if (a.t_us, a.value.order) > (b.t_us, b.value.order) => verified.next(),
        (_, Some(_)) => estimated.next(),
        (Some(_), None) => verified.next(),
        (None, None) => None,
    });
    latency_metric(
        merged.take(SAMPLE_CAPACITY).map(|sample| sample.value.ms),
        INPUT_BOUNDS,
        Basis::Estimate,
    )
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Variant {
    Plain,
    Main,
}

impl Variant {
    fn parse(value: &Value) -> Result<Self, &'static str> {
        match value.as_str() {
            Some("plain") => Ok(Self::Plain),
            Some("main") => Ok(Self::Main),
            _ => Err("invalid_input"),
        }
    }
}

#[derive(Clone, Copy)]
struct Reply {
    t_us: u64,
    ms: f64,
}

struct Probe {
    tick: u64,
    variant: Variant,
    reply: Option<Reply>,
}

struct Run {
    id: u64,
    start_us: u64,
    now_us: u64,
    frame_basis: Basis,
    frames: Window<u64, FRAME_CAPACITY>,
    last_frame: Option<(u64, u64)>,
    probes: Window<Probe, PING_CAPACITY>,
    network: Samples,
    game: Samples,
    presented: Samples,
    estimate: Samples,
    sample_order: u64,
}

impl Run {
    fn new(id: u64, t_us: u64, frame_basis: Basis) -> Self {
        Self {
            id,
            start_us: t_us,
            now_us: t_us,
            frame_basis,
            frames: Window::new(),
            last_frame: None,
            probes: Window::new(),
            network: Window::new(),
            game: Window::new(),
            presented: Window::new(),
            estimate: Window::new(),
            sample_order: 0,
        }
    }

    fn advance(&mut self, t_us: u64) {
        self.now_us = self.now_us.max(t_us);
        self.frames
            .prune(self.now_us.saturating_sub(FRAME_WINDOW_US));
        self.probes
            .prune(self.now_us.saturating_sub(PING_EXPIRY_US));
        let cutoff = self.now_us.saturating_sub(LATENCY_WINDOW_US);
        self.network.prune(cutoff);
        self.game.prune(cutoff);
        self.presented.prune(cutoff);
        self.estimate.prune(cutoff);
    }

    fn sample(&mut self, ms: f64) -> Latency {
        self.sample_order = self.sample_order.saturating_add(1);
        Latency {
            ms,
            order: self.sample_order,
        }
    }

    fn time(&self, input: &Map<String, Value>) -> Result<u64, &'static str> {
        let t_us = unsigned(required(input, "t_us")?)?;
        if t_us < self.start_us {
            return Err("invalid_input");
        }
        Ok(t_us)
    }

    fn report_frame(&mut self, input: &Map<String, Value>) -> Result<(), &'static str> {
        let t_us = self.time(input)?;
        let id = unsigned(required(input, "frame_id")?)?;
        let basis = frame_basis(input, "basis")?;
        if basis != self.frame_basis {
            return Ok(());
        }
        self.advance(t_us);
        if t_us < self.now_us.saturating_sub(FRAME_WINDOW_US)
            || self.last_frame.is_some_and(|(_, last)| last == id)
            || self.frames.entries.iter().any(|frame| frame.value == id)
        {
            return Ok(());
        }
        self.frames.insert(t_us, id);
        if self.last_frame.is_none_or(|(last_us, _)| t_us >= last_us) {
            self.last_frame = Some((t_us, id));
        }
        Ok(())
    }

    fn probe_index(&self, tick: u64, variant: Variant) -> Option<usize> {
        self.probes
            .entries
            .iter()
            .position(|entry| entry.value.tick == tick && entry.value.variant == variant)
    }

    fn track_ping(&mut self, input: &Map<String, Value>) -> Result<(), &'static str> {
        let t_us = self.time(input)?;
        let tick = unsigned(required(input, "tick")?)?;
        let variant = Variant::parse(required(input, "variant")?)?;
        self.advance(t_us);
        if t_us >= self.now_us.saturating_sub(PING_EXPIRY_US)
            && self.probe_index(tick, variant).is_none()
        {
            self.probes.insert(
                t_us,
                Probe {
                    tick,
                    variant,
                    reply: None,
                },
            );
        }
        Ok(())
    }

    fn report_ping(&mut self, input: &Map<String, Value>) -> Result<(), &'static str> {
        let t_us = self.time(input)?;
        let tick = unsigned(required(input, "tick")?)?;
        let variant = Variant::parse(required(input, "variant")?)?;
        let ms = nonnegative_number(required(input, "rtt_ms")?)?;

        if let Some(index) = self.probe_index(tick, variant) {
            if t_us < self.probes.entries[index].t_us {
                return Err("invalid_input");
            }
        }
        self.advance(t_us);
        let Some(index) = self.probe_index(tick, variant) else {
            return Ok(());
        };
        let entry = &mut self.probes.entries[index].value;
        if entry.reply.is_some() {
            return Ok(());
        }
        entry.reply = Some(Reply { t_us, ms });

        if variant == Variant::Plain {
            let sample = self.sample(ms);
            self.network.insert(t_us, sample);
        }
        let counterpart = match variant {
            Variant::Plain => Variant::Main,
            Variant::Main => Variant::Plain,
        };
        if let Some(other_index) = self.probe_index(tick, counterpart) {
            if let Some(other) = self.probes.entries[other_index].value.reply {
                let (plain, main) = match variant {
                    Variant::Plain => (ms, other.ms),
                    Variant::Main => (other.ms, ms),
                };
                let sample = self.sample((main - plain).max(0.0));
                self.game.insert(t_us.max(other.t_us), sample);
                // A completed pair will never contribute again. Removing both
                // entries also makes any later duplicate reply unknown.
                self.probes.entries.remove(index.max(other_index));
                self.probes.entries.remove(index.min(other_index));
            }
        }
        Ok(())
    }

    fn report_tap(&mut self, input: &Map<String, Value>) -> Result<(), &'static str> {
        let t_us = self.time(input)?;
        let tap_us = unsigned(required(input, "tap_us")?)?;
        let elapsed = t_us.checked_sub(tap_us).ok_or("invalid_input")?;
        let basis = Basis::parse(required(input, "basis")?)?;
        if !matches!(basis, Basis::Presented | Basis::Estimate) {
            return Err("invalid_input");
        }
        self.advance(t_us);
        if t_us >= self.now_us.saturating_sub(LATENCY_WINDOW_US) {
            let sample = self.sample(elapsed as f64 / 1000.0);
            let pool = match basis {
                Basis::Presented => &mut self.presented,
                _ => &mut self.estimate,
            };
            pool.insert(t_us, sample);
        }
        Ok(())
    }

    fn snapshot(&mut self, t_us: u64, caps: Caps, idle: bool) -> Metrics {
        self.advance(t_us);
        let n = self.frames.entries.len();
        let fps = if t_us - self.start_us < FRAME_WINDOW_US {
            Metric {
                state: State::Measuring,
                value: None,
                p50: None,
                p95: None,
                n,
                basis: self.frame_basis,
            }
        } else {
            let value = n as f64 / 2.0;
            let state = match caps.minimum {
                Some(cap) if !idle => fps_grade(value, cap),
                _ => State::Ready,
            };
            Metric {
                state,
                value: Some(value),
                p50: None,
                p95: None,
                n,
                basis: self.frame_basis,
            }
        };
        Metrics {
            fps,
            network: latency_metric(
                self.network.entries.iter().map(|sample| sample.value.ms),
                RTT_BOUNDS,
                Basis::Probe,
            ),
            game: latency_metric(
                self.game.entries.iter().map(|sample| sample.value.ms),
                RTT_BOUNDS,
                Basis::Probe,
            ),
            input: input_metric(&self.presented, &self.estimate),
        }
    }

    fn footprint(&self) -> Footprint {
        self.frames
            .footprint()
            .add(self.probes.footprint())
            .add(self.network.footprint())
            .add(self.game.footprint())
            .add(self.presented.footprint())
            .add(self.estimate.footprint())
    }
}

#[derive(Default)]
pub(crate) struct MetricsSession {
    run: Option<Run>,
}

impl MetricsSession {
    pub(crate) fn footprint(&self) -> Footprint {
        self.run
            .as_ref()
            .map_or_else(Footprint::default, Run::footprint)
    }

    pub(crate) fn call(&mut self, method: &str, input: &Map<String, Value>) -> CoreResult {
        if method == "footprint" {
            let footprint = self.footprint();
            return Ok(
                json!({"ok":true,"buffers":footprint.buffers,"retained":footprint.retained}),
            );
        }
        let id = run_id(input)?;
        match method {
            "metrics_start" => {
                let t_us = unsigned(required(input, "t_us")?)?;
                let basis = frame_basis(input, "frame_basis")?;
                self.run = Some(Run::new(id, t_us, basis));
            }
            "metrics_stop" => {
                if self.run.as_ref().is_some_and(|run| run.id == id) {
                    self.run = None;
                }
            }
            _ => {
                // Late replies may still be queued by a shell after stop.
                let Some(run) = self.run.as_mut().filter(|run| run.id == id) else {
                    return Ok(json!({"ok":true}));
                };
                match method {
                    "report_frame" => run.report_frame(input)?,
                    "track_ping" => run.track_ping(input)?,
                    "report_ping" => run.report_ping(input)?,
                    "report_tap" => run.report_tap(input)?,
                    _ => return Err("unknown_method"),
                }
            }
        }
        Ok(json!({"ok":true}))
    }

    pub(crate) fn snapshot(
        &mut self,
        input: &Map<String, Value>,
    ) -> Result<(Metrics, Caps), &'static str> {
        let id = run_id(input)?;
        let run = self
            .run
            .as_mut()
            .filter(|run| run.id == id)
            .ok_or("inactive_run")?;
        let t_us = run.time(input)?;
        let caps = Caps::parse(required(input, "caps")?)?;
        let idle = required(input, "idle")?.as_bool().ok_or("invalid_input")?;
        if t_us < run.now_us {
            return Err("invalid_input");
        }
        Ok((run.snapshot(t_us, caps, idle), caps))
    }
}

fn unsigned(value: &Value) -> Result<u64, &'static str> {
    if let Some(value) = value.as_u64() {
        return Ok(value);
    }
    // JSON has one number type; accept exactly integral doubles too.
    let value = value.as_f64().ok_or("invalid_input")?;
    if value >= 0.0 && value < u64::MAX as f64 && value.fract() == 0.0 {
        Ok(value as u64)
    } else {
        Err("invalid_input")
    }
}

fn nonnegative_number(value: &Value) -> Result<f64, &'static str> {
    value
        .as_f64()
        .filter(|value| value.is_finite() && *value >= 0.0)
        .ok_or("invalid_input")
}

fn run_id(input: &Map<String, Value>) -> Result<u64, &'static str> {
    let id = unsigned(required(input, "run")?)?;
    if id == 0 {
        Err("invalid_input")
    } else {
        Ok(id)
    }
}

fn frame_basis(input: &Map<String, Value>, field: &str) -> Result<Basis, &'static str> {
    let basis = Basis::parse(required(input, field)?)?;
    if matches!(basis, Basis::Presented | Basis::Drawn) {
        Ok(basis)
    } else {
        Err("invalid_input")
    }
}
