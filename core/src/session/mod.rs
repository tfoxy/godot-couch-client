//! Session v1 policy. Transport and receiver lifetimes belong to the shell.
mod gesture;
#[cfg(feature = "guest")]
pub mod guest;
mod movement;
mod offer;
pub(crate) mod pairing;
pub(crate) mod players;
pub(crate) mod profile;
mod wire;

use super::{required, CoreResult};
use crate::schema::retain_fields;
use offer::{tier, TIERS};
use serde_json::{json, Map, Value};
use std::collections::BTreeSet;

type Object = Map<String, Value>;

fn exact(value: &Value, fields: &[&str]) -> Option<()> {
    let map = value.as_object()?;
    (map.len() == fields.len() && fields.iter().all(|k| map.contains_key(*k))).then_some(())
}

// Godot may serialize a whole number with a fractional part of zero.
fn number(v: &Value) -> Option<u32> {
    let n = v.as_f64()?;
    (n == (n as u32) as f64).then_some(n as u32)
}

fn aspect_ratio(v: &Value) -> Option<f64> {
    v.as_f64().filter(|n| (0.25..=5.0).contains(n))
}

fn plain(v: &Value, max: usize) -> Option<&str> {
    v.as_str().filter(|s| is_plain(s, max))
}

fn is_plain(s: &str, max: usize) -> bool {
    !s.trim().is_empty() && s.len() <= max && !s.chars().any(char::is_control)
}

fn identifier(s: &str) -> bool {
    (1..=64).contains(&s.len())
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._:-".contains(&c))
}

fn id(v: &Value) -> Option<&str> {
    v.as_str().filter(|s| identifier(s))
}

fn known_refusal_code(code: &str) -> bool {
    matches!(
        code,
        "name-unknown"
            | "place-taken"
            | "access-off"
            | "picture-unsupported"
            | "approval-needed"
            | "unavailable"
            | "screen-closed"
    )
}

/// The steps of a join a `progress` record may name.
fn known_stage(stage: &str) -> bool {
    matches!(stage, "seat" | "starting" | "joining" | "picture")
}

fn screen_reason(value: &Value) -> Option<&str> {
    value.as_str().filter(|reason| {
        matches!(
            *reason,
            "dialog" | "menu" | "settings" | "main_menu" | "unreadable"
        )
    })
}

// A digest or a stream id of `len` hex digits, as the wire writes them.
fn lower_hex(s: &str, len: usize) -> bool {
    s.len() == len
        && s.bytes()
            .all(|c| c.is_ascii_hexdigit() && !c.is_ascii_uppercase())
}

fn settings(v: &Value) -> Option<()> {
    let map = v.as_object()?;
    (map.len() <= wire::LIMIT
        && map.iter().all(|(k, v)| {
            identifier(k) && (v.is_boolean() || v.is_number() || plain(v, 256).is_some())
        }))
    .then_some(())
}

// A list of at most `max` different ids.
fn distinct_ids(v: &Value, max: usize) -> Option<()> {
    let list = v.as_array()?;
    (list.len() <= max).then_some(())?;
    let mut seen = BTreeSet::new();
    for value in list {
        seen.insert(id(value)?).then_some(())?;
    }
    Some(())
}

// How touch behaves on the host: three switches, then two lifts in pixels.
const GESTURES: [&str; 5] = [
    "oneTapActs",
    "releaseClearsFocus",
    "returnsCanceled",
    "peekLift",
    "dragLift",
];

fn host_gestures(v: &Value) -> Option<()> {
    exact(v, &GESTURES)?;
    for (index, key) in GESTURES.iter().enumerate() {
        if index < 3 {
            v[*key].as_bool()?;
        } else {
            v[*key].as_f64().filter(|n| (0.0..=4096.0).contains(n))?;
        }
    }
    Some(())
}

fn action(v: &Value, selected: usize) -> Option<()> {
    let mut fields = vec!["kind"];
    match v["kind"].as_str()? {
        "action" | "seat" if TIERS[selected] != "C" => {
            fields.extend(["id", "revision"]);
            id(&v["id"])?;
            number(&v["revision"]).filter(|n| *n > 0)?;
        }
        kind @ ("key" | "pad") => {
            let control = if kind == "key" { "key" } else { "input" };
            fields.extend([control, "pressed"]);
            id(&v[control])?;
            v["pressed"].as_bool()?;
        }
        kind @ ("move" | "button" | "wheel") => {
            fields.extend(["x", "y"]);
            v["x"].as_f64()?;
            v["y"].as_f64()?;
            // The shell's marks of a touch, and of who decided it.
            if kind != "wheel" && v.get("pointer").is_some() {
                matches!(v["pointer"].as_str()?, "touch" | "touchGesture").then_some(())?;
                fields.push("pointer");
            }
            match kind {
                "button" => {
                    fields.extend(["button", "pressed"]);
                    if !matches!(v["button"].as_str()?, "left" | "middle" | "right") {
                        return None;
                    }
                    let pressed = v["pressed"].as_bool()?;
                    if let Some(cancelled) = v.get("cancelled") {
                        (*cancelled == true && !pressed && v["pointer"] == "touchGesture")
                            .then_some(())?;
                        fields.push("cancelled");
                    }
                }
                "wheel" => {
                    fields.push("ticks");
                    if !matches!(v["ticks"].as_f64()?, -1.0 | 1.0) {
                        return None;
                    }
                }
                _ => {}
            }
        }
        _ => return None,
    }
    exact(v, &fields)
}

// What a later minor added to known records and a view uses only when it
// negotiated it. The default is none of it.
#[derive(Clone, Copy, Default)]
struct Extensions {
    web_transport: bool,
    audio: bool,
    players: bool,
    aspect: bool,
    ticketed: bool,
}

// The host records this client knows, with the fields of each besides `type`
// and `viewGeneration`.
fn host_fields(kind: &str, extensions: Extensions) -> Option<&'static [&'static str]> {
    Some(match kind {
        "audio" if extensions.audio => &["state"],
        "ending" if extensions.aspect => &["reason"],
        "denied" if extensions.ticketed => &["text", "code", "reason"],
        "denied" => &["text", "code"],
        "level" if extensions.ticketed => &["level"],
        "screen" if extensions.ticketed => &["reason", "text"],
        "screenOpen" if extensions.ticketed => &[],
        "progress" => &["text", "stage"],
        "attempt" => &["attemptId"],
        "seat" if extensions.players => &["seatId", "playerId"],
        "seat" => &["seatId"],
        "access" => &["allowed"],
        "stream" => &["descriptor", "presentationRevision"],
        "settings" => &[
            "values",
            "unavailable",
            "sharedScreen",
            "inUse",
            "gestures",
            "chosen",
        ],
        "result" => &["requestId", "outcome", "hostFrame"],
        "choices" => &["revision", "actions", "seats"],
        "objects" => &["sequence", "frame", "objects"],
        _ => return None,
    })
}

/// Drop what a later minor added to a known host record. A record of an unknown
/// type is left as it is. Only a view with a negotiated minor calls this. A
/// descriptor's `webTransport` and `audio`, a seat's `playerId`, and the
/// `audio` and `ending` records are such additions unless the view negotiated
/// them. The profile handle passes the default and routes the records to control.
fn drop_extras(record: &mut Value, extensions: Extensions) {
    let kind = record["type"].as_str();
    let Some(fields) = kind.and_then(|kind| host_fields(kind, extensions)) else {
        return;
    };
    let Some(map) = record.as_object_mut() else {
        return;
    };
    map.retain(|k, _| k == "type" || k == "viewGeneration" || fields.contains(&k.as_str()));
    if let Some(stream) = map.get_mut("descriptor") {
        let mut kept = vec![
            "url",
            "resourceBase",
            "token",
            "protocol",
            "presentation",
            "inputEcho",
        ];
        if extensions.web_transport {
            kept.push("webTransport");
            if let Some(endpoint) = stream.get_mut("webTransport") {
                retain_fields(endpoint, web_transport_fields(extensions.ticketed));
            }
        }
        if extensions.audio {
            kept.push("audio");
            if let Some(audio) = stream.get_mut("audio") {
                retain_fields(audio, &AUDIO);
            }
        }
        retain_fields(stream, &kept);
    }
    if let Some(gestures) = map.get_mut("gestures") {
        retain_fields(gestures, &GESTURES);
    }
    if let Some(rows) = map.get_mut("objects").and_then(Value::as_array_mut) {
        rows.iter_mut().for_each(movement::drop_row_extras);
    }
}

// Where the host serves WebTransport. The shell supplies the address.
fn web_transport_fields(ticketed: bool) -> &'static [&'static str] {
    if ticketed {
        &["port", "certificateHashes", "admission"]
    } else {
        &["port", "certificateHashes"]
    }
}

// The credential of the host's sound track, on a stream that has one.
const AUDIO: [&str; 1] = ["token"];

fn audio_member(v: &Value) -> Option<()> {
    exact(v, &AUDIO)?;
    lower_hex(v["token"].as_str()?, 64).then_some(())
}

fn web_transport_endpoint(v: &Value, ticketed: bool) -> Option<()> {
    exact(v, web_transport_fields(ticketed))?;
    if ticketed && !pairing::valid_digest(&v["admission"]) {
        return None;
    }
    matches!(number(&v["port"]), Some(1..=65535)).then_some(())?;
    let hashes = v["certificateHashes"].as_array()?;
    ((1..=4).contains(&hashes.len())
        && hashes
            .iter()
            .all(|hash| hash.as_str().is_some_and(|h| lower_hex(h, 64))))
    .then_some(())
}

fn descriptor(v: &Value, extensions: Extensions) -> Option<()> {
    let mut fields = vec!["url", "resourceBase", "token", "protocol", "presentation"];
    if let Some(echo) = v.get("inputEcho") {
        echo.as_bool()?;
        fields.push("inputEcho");
    }
    if let Some(endpoint) = v.get("webTransport").filter(|_| extensions.web_transport) {
        web_transport_endpoint(endpoint, extensions.ticketed)?;
        fields.push("webTransport");
    }
    if let Some(audio) = v.get("audio").filter(|_| extensions.audio) {
        audio_member(audio)?;
        fields.push("audio");
    }
    exact(v, &fields)?;
    plain(&v["url"], 2048)?;
    plain(&v["resourceBase"], 2048)?;
    id(&v["token"])?;
    let size = v["presentation"].as_array()?;
    (number(&v["protocol"]) == Some(24)
        && size.len() == 2
        && size.iter().all(|n| matches!(number(n), Some(1..=99999))))
    .then_some(())
}

// The receiver owns sampling. An unusable optional tag must never drop a release.
fn tap_echo(event: &Value) -> Option<Value> {
    let tag = event.get("inputEcho")?;
    let action = &event["action"];
    if action["kind"] != "button" || action["pressed"] != false {
        return None;
    }
    exact(tag, &["stream_id", "run", "seq"])?;
    let stream = tag["stream_id"].as_str()?;
    if !lower_hex(stream, 32) {
        return None;
    }
    let positive = |value: &Value| {
        let n = value.as_f64()?;
        (n.fract() == 0.0 && (1.0..=9_007_199_254_740_991.0).contains(&n)).then_some(n as u64)
    };
    let run = positive(&tag["run"])?;
    let seq = positive(&tag["seq"])?;
    Some(json!({"stream_id":stream,"run":run,"seq":seq}))
}

#[derive(Default)]
pub(super) struct Control {
    generation: u32,
    active: Option<Attempt>,
}

#[derive(Default)]
struct Attempt {
    selected: usize,
    joined: bool,
    draining_profile: bool,
    drag_continuity: bool,
    stream_identity: bool,
    host_shaders: bool,
    extensions: Extensions,
    // The stream descriptor had `audio`: there is a track to ask the host for.
    audio_stream: bool,
    // Last ratio sent to the host, including in the join.
    last_aspect: Option<f64>,
    languages: Vec<Value>,
    minor: Option<u32>,
    seated: bool,
    allowed: bool,
    stream_revision: Option<u32>,
    echo_supported: bool,
    // `returnsCanceled` of the host's last `gestures`; none until it sent one.
    returns_canceled: Option<bool>,
    attempt_id: Option<String>,
    displayed: Option<u32>,
    displayed_stream: Option<String>,
    receipted: bool,
    sequence: u32,
    pending: BTreeSet<u32>,
}

fn send(message: Value) -> Value {
    json!({"type":"send","message":message})
}

fn release() -> Value {
    json!({"type":"release"})
}

impl Control {
    pub(super) fn call(&mut self, method: &str, args: &Object) -> CoreResult {
        if method == "session_start" {
            if self.active.is_some() {
                return Err("already_active");
            }
            let ticketed = match args.get("ticketed") {
                Some(value) => value.as_bool().ok_or("invalid_input")?,
                None => false,
            };
            let (selected, mut result) = match offer::negotiate(args, ticketed)? {
                offer::Negotiated::Ready(selected, result) => (selected, result),
                offer::Negotiated::Refused(reply) => return Ok(reply),
            };
            self.generation = self
                .generation
                .checked_add(1)
                .ok_or("generation_exhausted")?;
            self.active = Some(Attempt {
                selected,
                drag_continuity: result["dragContinuity"] == true,
                stream_identity: result["streamIdentity"] == true,
                host_shaders: result["hostShaders"] == true,
                extensions: Extensions {
                    web_transport: result["webTransport"] == true,
                    audio: result["audio"] == true,
                    players: result["players"] == true,
                    aspect: result["aspect"] == true,
                    ticketed,
                },
                languages: result["languages"].as_array().cloned().unwrap_or_default(),
                minor: number(&result["minor"]),
                ..Attempt::default()
            });
            result["ok"] = true.into();
            result["viewGeneration"] = self.generation.into();
            return Ok(result);
        }
        let generation = number(required(args, "viewGeneration")?).ok_or("invalid_input")?;
        if generation != self.generation || self.active.is_none() {
            return Err("stale_generation");
        }
        let event = required(args, "event")?;
        let attempt = self.active.as_mut().unwrap();
        let mut effects = Vec::new();
        let result = attempt.apply(generation, event, &mut effects);
        match result {
            Ok(()) => Ok(json!({"ok":true,"effects":effects})),
            Err(
                reason @ ("invalid_input" | "wrong_phase" | "stale_revision" | "access_required"
                | "stale_generation"),
            ) => Err(reason),
            Err(reason) => {
                self.active = None;
                effects.push(release());
                effects.push(json!({"type":"close","reason":reason}));
                Ok(json!({"ok":false,"effects":effects}))
            }
        }
    }
}

type Transition = Result<(), &'static str>;

impl Attempt {
    fn apply(&mut self, generation: u32, event: &Value, effects: &mut Vec<Value>) -> Transition {
        let kind = event["type"].as_str().ok_or("invalid_input")?;
        let check = |fields: &[&str]| exact(event, fields).ok_or("invalid_input");
        match kind {
            "disconnect" | "leave" => {
                check(&["type"])?;
                if kind == "leave" && self.joined {
                    effects.push(send(json!({"type":"leave","viewGeneration":generation})));
                }
                return Err(if kind == "leave" {
                    "left"
                } else {
                    "disconnected"
                });
            }
            "fallback" => {
                check(&["type", "layer"])?;
                let next = tier(&event["layer"]).ok_or("invalid_input")?;
                if next >= self.selected {
                    return Err("wrong_phase");
                }
                self.draining_profile = self.joined && TIERS[next] == "C";
                self.selected = next;
                if next == 0 {
                    self.stream_identity = false;
                    self.displayed_stream = None;
                }
                effects.push(json!({"type":"discardAbove","layer":TIERS[next]}));
                if self.joined {
                    effects.push(send(
                        json!({"type":"fallback","viewGeneration":generation,"layer":TIERS[next]}),
                    ));
                }
            }
            "join" => {
                let seat = event.get("seatId");
                let player = event.get("playerId");
                let mut fields = vec!["type", "name"];
                if let Some(value) = seat {
                    fields.push("seatId");
                    if TIERS[self.selected] == "C" || id(value).is_none() || player.is_some() {
                        return Err("invalid_input");
                    }
                }
                if let Some(value) = player {
                    fields.push("playerId");
                    if !self.extensions.players || id(value).is_none() {
                        return Err("invalid_input");
                    }
                }
                let lang = event.get("lang");
                if let Some(tag) = lang {
                    fields.push("lang");
                    if !self.languages.contains(tag) {
                        return Err("invalid_input");
                    }
                }
                let aspect = if let Some(value) = event.get("aspect") {
                    fields.push("aspect");
                    if !self.extensions.aspect {
                        return Err("invalid_input");
                    }
                    Some(aspect_ratio(value).ok_or("invalid_input")?)
                } else {
                    None
                };
                check(&fields)?;
                if self.joined {
                    return Err("wrong_phase");
                }
                let name = plain(&event["name"], 256).ok_or("invalid_input")?;
                self.joined = true;
                let shaders = if self.host_shaders { "host" } else { "parametersOnly" };
                let mut message = json!({"type":"join","sessionVersion":1,"viewGeneration":generation,
                    "name":name,"layer":TIERS[self.selected],"streamVersion":24,"shaderMode":shaders});
                if let Some(tag) = lang {
                    message["lang"] = tag.clone();
                }
                if let Some(minor) = self.minor {
                    message["minor"] = minor.into();
                }
                if self.drag_continuity && TIERS[self.selected] != "C" {
                    message["dragContinuity"] = true.into();
                }
                if self.stream_identity {
                    message["streamIdentity"] = true.into();
                }
                if self.extensions.web_transport {
                    message["webTransport"] = true.into();
                }
                if self.extensions.audio {
                    message["audio"] = true.into();
                }
                if let Some(value) = seat {
                    message["seatId"] = value.clone();
                }
                if let Some(value) = player {
                    message["playerId"] = value.clone();
                }
                if let Some(value) = aspect {
                    message["aspect"] = value.into();
                    self.last_aspect = Some(value);
                }
                effects.push(send(message));
            }
            _ if !self.joined => return Err("wrong_phase"),
            "receive" => {
                check(&["type", "text"])?;
                let text = event["text"].as_str().ok_or("invalid_input")?;
                let limit = if self.draining_profile {
                    32768
                } else {
                    wire::MAX_BYTES
                };
                let mut message = wire::parse_bounded(text, limit).ok_or("invalid_control")?;
                if self.minor.is_some() {
                    drop_extras(&mut message, self.extensions);
                }
                // A seat relay may already have sent a final full update when
                // the client downgrades. This exception never applies to C joins.
                let discard = self.draining_profile
                    && (movement::snapshot(generation, &message, self.drag_continuity).is_some()
                        || (text.len() <= wire::MAX_BYTES
                            && profile::choice_revision(generation, &message).is_some()));
                if !discard {
                    if text.len() > wire::MAX_BYTES {
                        return Err("invalid_control");
                    }
                    self.receive(generation, &message, effects)?;
                }
            }
            "submitted" => {
                let stream = if self.stream_identity {
                    check(&["type", "displayedRevision", "streamId"])?;
                    Some(
                        event["streamId"]
                            .as_str()
                            .filter(|id| lower_hex(id, 32))
                            .ok_or("invalid_input")?,
                    )
                } else {
                    check(&["type", "displayedRevision"])?;
                    None
                };
                let expected = self.stream_revision.ok_or("wrong_phase")?;
                let revision = number(&event["displayedRevision"]).ok_or("invalid_input")?;
                if revision != expected {
                    return Err("stale_revision");
                }
                self.displayed = Some(revision);
                if stream != self.displayed_stream.as_deref() {
                    self.displayed_stream = stream.map(str::to_owned);
                    self.receipted = false;
                }
            }
            "input" => {
                if event.get("inputEcho").is_some() {
                    check(&["type", "action", "displayedRevision", "inputEcho"])?;
                } else {
                    check(&["type", "action", "displayedRevision"])?;
                }
                if !self.allowed {
                    return Err("access_required");
                }
                let revision = self.displayed.ok_or("wrong_phase")?;
                if number(&event["displayedRevision"]) != Some(revision) {
                    return Err("stale_revision");
                }
                action(&event["action"], self.selected).ok_or("invalid_input")?;
                if self.pending.len() == wire::LIMIT {
                    return Err("overflow");
                }
                self.sequence = self.sequence.checked_add(1).ok_or("overflow")?;
                self.pending.insert(self.sequence);
                let mut message = json!({"type":"input","viewGeneration":generation,
                    "displayedRevision":revision,"sequence":self.sequence,"requestId":self.sequence,"action":event["action"]});
                // Shells always pass the marks. They go out only as far as
                // the host said it reads them.
                if let Some(sent) = message["action"].as_object_mut() {
                    if self.returns_canceled.is_none() {
                        sent.remove("pointer");
                    }
                    if self.returns_canceled != Some(true) {
                        sent.remove("cancelled");
                    }
                }
                if self.echo_supported {
                    if let Some(tag) = tap_echo(event) {
                        message["inputEcho"] = tag;
                    }
                }
                effects.push(send(message));
            }
            "settings" => {
                check(&["type", "values"])?;
                if !self.allowed || !self.seated {
                    return Err("access_required");
                }
                settings(&event["values"]).ok_or("invalid_input")?;
                let message =
                    json!({"type":"settings","viewGeneration":generation,"values":event["values"]});
                if message.to_string().len() > wire::MAX_BYTES {
                    return Err("overflow");
                }
                effects.push(send(message));
            }
            // Sound is the player's own, so it needs no access to the host.
            "audio" => {
                check(&["type", "on"])?;
                let on = event["on"].as_bool().ok_or("invalid_input")?;
                if !self.audio_stream {
                    return Err("wrong_phase");
                }
                effects.push(send(
                    json!({"type":"audio","viewGeneration":generation,"on":on}),
                ));
            }
            "aspect" => {
                check(&["type", "aspect"])?;
                let aspect = aspect_ratio(&event["aspect"]).ok_or("invalid_input")?;
                if !self.extensions.aspect || self.stream_revision.is_none() {
                    return Err("wrong_phase");
                }
                if self.last_aspect != Some(aspect) {
                    self.last_aspect = Some(aspect);
                    effects.push(send(
                        json!({"type":"aspect","viewGeneration":generation,"aspect":aspect}),
                    ));
                }
            }
            _ => return Err("invalid_input"),
        }
        if !self.receipted && self.displayed.is_some() {
            if let Some(id) = &self.attempt_id {
                let mut message =
                    json!({"type":"firstFrame","viewGeneration":generation,"attemptId":id});
                if let Some(stream) = &self.displayed_stream {
                    message["streamId"] = stream.as_str().into();
                }
                effects.push(send(message));
                self.receipted = true;
            }
        }
        Ok(())
    }

    fn receive(&mut self, generation: u32, m: &Value, effects: &mut Vec<Value>) -> Transition {
        let bad = "invalid_control";
        let view = number(&m["viewGeneration"]).ok_or(bad)?;
        if view < generation {
            return Err("stale_generation");
        }
        if view != generation {
            return Err(bad);
        }
        let check = |field: &str| exact(m, &["type", "viewGeneration", field]).ok_or(bad);
        match m["type"].as_str().ok_or(bad)? {
            "progress" => {
                // A minor host's record has only known fields left.
                if self.minor.is_none() {
                    check("text")?;
                }
                plain(&m["text"], 256).ok_or(bad)?;
                // A stage this client cannot use is dropped; the text still shows.
                let mut effect = m.clone();
                if let Some(map) = effect.as_object_mut() {
                    if !map.get("stage").and_then(Value::as_str).is_some_and(known_stage) {
                        map.remove("stage");
                    }
                }
                effects.push(effect);
            }
            "denied" => {
                let text = plain(&m["text"], 256).ok_or(bad)?;
                let mut effect = json!({"type":"denied","viewGeneration":generation,"text":text});
                if self.minor.is_some() {
                    if let Some(value) = m.get("code") {
                        let code = value.as_str().ok_or(bad)?;
                        if known_refusal_code(code) {
                            effect["code"] = code.into();
                            if self.extensions.ticketed && code == "screen-closed" {
                                effect["reason"] = screen_reason(&m["reason"]).ok_or(bad)?.into();
                            }
                        }
                    }
                } else {
                    check("text")?;
                }
                effects.push(effect);
                return Err("denied");
            }
            "level" if self.extensions.ticketed => {
                check("level")?;
                matches!(m["level"].as_str(), Some("player" | "play" | "full"))
                    .then_some(())
                    .ok_or(bad)?;
                effects.push(m.clone());
            }
            "screen" if self.extensions.ticketed => {
                exact(m, &["type", "viewGeneration", "reason", "text"]).ok_or(bad)?;
                screen_reason(&m["reason"]).ok_or(bad)?;
                plain(&m["text"], 256).ok_or(bad)?;
                effects.push(m.clone());
            }
            "screenOpen" if self.extensions.ticketed => {
                exact(m, &["type", "viewGeneration"]).ok_or(bad)?;
                effects.push(m.clone());
            }
            "attempt" => {
                check("attemptId")?;
                let id = id(&m["attemptId"]).ok_or(bad)?;
                if self.attempt_id.as_ref().is_some_and(|old| old != id) {
                    return Err(bad);
                }
                self.attempt_id = Some(id.to_owned());
            }
            "seat" if !self.seated => {
                if self.extensions.players {
                    exact(m, &["type", "viewGeneration", "seatId", "playerId"]).ok_or(bad)?;
                    id(&m["playerId"]).ok_or(bad)?;
                } else {
                    check("seatId")?;
                }
                id(&m["seatId"]).ok_or(bad)?;
                self.seated = true;
                effects.push(m.clone());
            }
            "access" => {
                check("allowed")?;
                let allowed = m["allowed"].as_bool().ok_or(bad)?;
                if self.allowed && !allowed {
                    self.pending.clear();
                    effects.push(release());
                }
                self.allowed = allowed;
                effects.push(m.clone());
            }
            "stream" if self.seated && self.stream_revision.is_none() => {
                exact(
                    m,
                    &[
                        "type",
                        "viewGeneration",
                        "descriptor",
                        "presentationRevision",
                    ],
                )
                .ok_or(bad)?;
                descriptor(&m["descriptor"], self.extensions).ok_or(bad)?;
                self.stream_revision = Some(number(&m["presentationRevision"]).ok_or(bad)?);
                self.echo_supported = m["descriptor"]["inputEcho"] == true;
                // Without the negotiation the member never got this far.
                self.audio_stream = m["descriptor"].get("audio").is_some();
                effects.push(m.clone());
            }
            "settings" if self.seated => {
                // A minor host's record has only known fields left.
                if self.minor.is_none() {
                    check("values")?;
                }
                settings(&m["values"]).ok_or(bad)?;
                if let Some(list) = m.get("unavailable") {
                    distinct_ids(list, wire::LIMIT).ok_or(bad)?;
                }
                if let Some(shared) = m.get("sharedScreen") {
                    shared.as_bool().ok_or(bad)?;
                }
                if let Some(in_use) = m.get("inUse") {
                    in_use.as_bool().ok_or(bad)?;
                }
                if let Some(gestures) = m.get("gestures") {
                    host_gestures(gestures).ok_or(bad)?;
                    self.returns_canceled = gestures["returnsCanceled"].as_bool();
                }
                // What the player chose in the picture, out of these values.
                if let Some(list) = m.get("chosen") {
                    distinct_ids(list, wire::LIMIT).ok_or(bad)?;
                    let mut keys = list.as_array().into_iter().flatten();
                    keys.all(|key| key.as_str().is_some_and(|key| m["values"].get(key).is_some()))
                        .then_some(())
                        .ok_or(bad)?;
                }
                effects.push(m.clone());
            }
            "result" => {
                exact(
                    m,
                    &[
                        "type",
                        "viewGeneration",
                        "requestId",
                        "outcome",
                        "hostFrame",
                    ],
                )
                .ok_or(bad)?;
                let request = number(&m["requestId"]).ok_or(bad)?;
                number(&m["hostFrame"]).ok_or(bad)?;
                if request == 0
                    || request > self.sequence
                    || !matches!(
                        m["outcome"].as_str(),
                        Some("ok" | "refused" | "accessDenied")
                    )
                {
                    return Err(bad);
                }
                if self.pending.remove(&request) {
                    effects.push(m.clone());
                }
            }
            "audio" if self.audio_stream => {
                check("state")?;
                matches!(m["state"].as_str(), Some("on" | "off" | "unavailable"))
                    .then_some(())
                    .ok_or(bad)?;
                effects.push(m.clone());
            }
            "ending" if self.extensions.aspect => {
                check("reason")?;
                let reason = m["reason"].as_str().ok_or(bad)?;
                return Err(if reason == "presentation" {
                    "presentation"
                } else {
                    "disconnected"
                });
            }
            // A later minor's record type changes nothing. A known type gets
            // here only in a wrong phase, and still fails.
            kind if self.minor.is_some() && host_fields(kind, self.extensions).is_none() => {}
            _ => return Err(bad),
        }
        Ok(())
    }
}
