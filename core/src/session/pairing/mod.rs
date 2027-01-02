//! Device-side admission. A handle is bound to one open control socket by its caller.
mod address;
mod bytes;
#[cfg(not(target_arch = "wasm32"))]
mod native;

use super::{exact, number, plain, wire, Object};
use crate::CoreResult;
use bytes::{binary, browser_proof, browser_qr, encode, equal, Digest, Id};
use serde_json::{json, Value};

#[cfg(not(target_arch = "wasm32"))]
pub(crate) use native::native_call;

const MACHINE_MS: u64 = 10_000;
const HUMAN_MS: u64 = 90_000;
const MAX_RECORD: usize = 4096;
const MAX_CLOCK_MS: u64 = 9_007_199_254_740_991 - HUMAN_MS;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Browser,
    Guest,
    #[cfg(not(target_arch = "wasm32"))]
    App,
}

struct Credential {
    id: Id,
    key: Digest,
}

struct QrRequest {
    client: Id,
    name: String,
    nonce: Digest,
    secret: Id,
}

// A QR challenge and its device nonce may not be used again for possession.
struct PriorChallenge {
    host: Digest,
    device: Digest,
}

enum Phase {
    QrChallenge(QrRequest),
    NameWaiting,
    WebKey,
    WebChallenge {
        credential: Credential,
        stored: bool,
        prior: Option<PriorChallenge>,
    },
    Store {
        message: Value,
        next: Box<Phase>,
    },
    Admitted,
    #[cfg(not(target_arch = "wasm32"))]
    Native(native::Phase),
}

pub(crate) struct Pairing {
    kind: Kind,
    fingerprint: Digest,
    address: String,
    phase: Option<Phase>,
    last_ms: u64,
    deadline: u64,
    human_end: u64,
    #[cfg(not(target_arch = "wasm32"))]
    certificate: Value,
    #[cfg(not(target_arch = "wasm32"))]
    returning_app: bool,
}

pub(crate) fn call(state: &mut Option<Box<Pairing>>, method: &str, input: &Object) -> CoreResult {
    if method == "pairing_start" {
        if state.is_some() {
            return Err("already_active");
        }
        let (pairing, mut reply) = Pairing::start(input)?;
        reply["deadlineMs"] = pairing.deadline.into();
        *state = Some(Box::new(pairing));
        return Ok(reply);
    }
    let pairing = state.as_mut().ok_or("pairing_not_started")?;
    let mut reply = pairing.event(input);
    if pairing.phase.is_none() {
        *state = None;
    } else if let Ok(ref mut response) = reply {
        response["deadlineMs"] = pairing.deadline.into();
    }
    reply
}

fn now_ms(value: &Value) -> Option<u64> {
    let n = value.as_f64()?;
    (n >= 0.0 && n <= MAX_CLOCK_MS as f64 && n == n.trunc()).then_some(n as u64)
}

fn fields(input: &Object, extra: &[&str]) -> Option<()> {
    (input.len() == extra.len() + 2
        && input.contains_key("mode")
        && input.contains_key("nowMs")
        && extra.iter().all(|key| input.contains_key(*key)))
    .then_some(())
}

fn name(input: &Object) -> Option<&str> {
    plain(input.get("name")?, 256)
}

// Fingerprints and WebTransport admission values share the canonical 32-byte encoding.
pub(super) fn valid_digest(value: &Value) -> bool {
    binary::<32>(value).is_some()
}

fn get_binary<const N: usize>(input: &Object, field: &str) -> Option<[u8; N]> {
    binary(input.get(field)?)
}

fn send(message: Value) -> Value {
    json!({"type":"send", "message":message})
}

fn ok(effects: Vec<Value>) -> Value {
    json!({"ok":true, "effects":effects})
}

impl Pairing {
    fn start(input: &Object) -> Result<(Self, Value), &'static str> {
        let now = input.get("nowMs").and_then(now_ms).ok_or("invalid_input")?;
        let mode = input
            .get("mode")
            .and_then(Value::as_str)
            .ok_or("invalid_input")?;
        let mut pairing = Self {
            kind: Kind::Browser,
            fingerprint: [0; 32],
            address: String::new(),
            phase: None,
            last_ms: now,
            deadline: now + MACHINE_MS,
            human_end: now + HUMAN_MS,
            #[cfg(not(target_arch = "wasm32"))]
            certificate: Value::Null,
            #[cfg(not(target_arch = "wasm32"))]
            returning_app: false,
        };
        let (phase, message) = match mode {
            "guest" => {
                fields(input, &["name", "ask"]).ok_or("invalid_input")?;
                let name = name(input).ok_or("invalid_input")?;
                if input["ask"] != false {
                    return Err("invalid_input");
                }
                pairing.kind = Kind::Guest;
                (Phase::Admitted, json!({"type":"guest", "name":name}))
            }
            "webQr" | "webName" | "webOpen" => pairing.web_start(mode, input)?,
            #[cfg(not(target_arch = "wasm32"))]
            "appQr" | "appProof" | "digits" => {
                pairing.kind = Kind::App;
                native::start(&mut pairing, mode, input)?
            }
            _ => return Err("invalid_input"),
        };
        pairing.phase = Some(phase);
        Ok((pairing, ok(vec![send(message)])))
    }

    fn web_start(&mut self, mode: &str, input: &Object) -> Result<(Phase, Value), &'static str> {
        self.fingerprint = get_binary(input, "k").ok_or("invalid_input")?;
        let address = input
            .get("address")
            .and_then(Value::as_str)
            .filter(|s| address::valid(s))
            .ok_or("invalid_input")?;
        self.address = address.to_owned();
        if mode == "webOpen" {
            fields(input, &["k", "address", "deviceId", "key"]).ok_or("invalid_input")?;
            let credential = Credential {
                id: get_binary(input, "deviceId").ok_or("invalid_input")?,
                key: get_binary(input, "key").ok_or("invalid_input")?,
            };
            return Ok((
                Phase::WebChallenge {
                    credential,
                    stored: true,
                    prior: None,
                },
                json!({"type":mode, "deviceId":input["deviceId"], "address":address}),
            ));
        }
        let client = get_binary::<16>(input, "clientId").ok_or("invalid_input")?;
        get_binary::<16>(input, "requestId").ok_or("invalid_input")?;
        let name = name(input).ok_or("invalid_input")?;
        let mut message = json!({"type":mode, "clientId":input["clientId"], "requestId":input["requestId"], "name":name, "address":address});
        let phase = if mode == "webQr" {
            fields(
                input,
                &[
                    "k",
                    "scanK",
                    "address",
                    "clientId",
                    "requestId",
                    "name",
                    "nonce",
                    "s",
                ],
            )
            .ok_or("invalid_input")?;
            let scanned = get_binary::<32>(input, "scanK").ok_or("invalid_input")?;
            if !equal(&self.fingerprint, &scanned) {
                return Err("changed-key");
            }
            let nonce = get_binary(input, "nonce").ok_or("invalid_input")?;
            let secret = get_binary(input, "s").ok_or("invalid_input")?;
            message["nonce"] = input["nonce"].clone();
            Phase::QrChallenge(QrRequest {
                client,
                name: name.to_owned(),
                nonce,
                secret,
            })
        } else {
            fields(input, &["k", "address", "clientId", "requestId", "name"])
                .ok_or("invalid_input")?;
            Phase::NameWaiting
        };
        Ok((phase, message))
    }

    fn event(&mut self, input: &Object) -> CoreResult {
        let now = input
            .get("nowMs")
            .and_then(now_ms)
            .filter(|n| *n >= self.last_ms)
            .ok_or("invalid_input")?;
        let event = input.get("event").ok_or("invalid_input")?;
        if input.len() != 2 {
            return Err("invalid_input");
        }
        // A machine response or human action arriving at its deadline is late.
        if now >= self.deadline {
            return Ok(self.close("expired", vec![]));
        }
        let reply = match event["type"].as_str().ok_or("invalid_input")? {
            "tick" if exact(event, &["type"]).is_some() => ok(vec![]),
            "disconnect" if exact(event, &["type"]).is_some() => self.close("disconnected", vec![]),
            "cancel" if exact(event, &["type"]).is_some() => self.cancel("cancelled"),
            "stored" if exact(event, &["type", "ok"]).is_some() => {
                self.stored(event["ok"].as_bool().ok_or("invalid_input")?, now)?
            }
            "receive" => {
                let text = event["text"].as_str().ok_or("invalid_input")?;
                let nonce = if event.get("nonce").is_some() {
                    exact(event, &["type", "text", "nonce"]).ok_or("invalid_input")?;
                    Some(binary(&event["nonce"]).ok_or("invalid_input")?)
                } else {
                    exact(event, &["type", "text"]).ok_or("invalid_input")?;
                    None
                };
                self.receive(text, nonce, now)?
            }
            #[cfg(not(target_arch = "wasm32"))]
            "answer" if exact(event, &["type", "yes"]).is_some() => {
                native::answer(self, event["yes"].as_bool().ok_or("invalid_input")?, now)?
            }
            _ => return Err("invalid_input"),
        };
        self.last_ms = now;
        Ok(reply)
    }

    fn close(&mut self, reason: &str, mut effects: Vec<Value>) -> Value {
        self.phase = None;
        effects.push(json!({"type":"close", "reason":reason}));
        json!({"ok":false, "effects":effects})
    }

    fn cancel(&mut self, reason: &str) -> Value {
        self.close(reason, vec![send(json!({"type":"cancel"}))])
    }

    fn machine(&mut self, phase: Phase, now: u64, effects: Vec<Value>) -> Value {
        self.phase = Some(phase);
        self.deadline = now + MACHINE_MS;
        ok(effects)
    }

    fn cap_human(&mut self, expires: &Value, now: u64) -> Option<u64> {
        let remaining = number(expires).filter(|n| (1..=90_000).contains(n))?;
        self.human_end = self.human_end.min(now + u64::from(remaining));
        self.deadline = self.human_end;
        Some(self.human_end - now)
    }

    fn stored(&mut self, success: bool, now: u64) -> CoreResult {
        match self.phase.as_mut() {
            Some(Phase::Store { .. }) | Some(Phase::WebChallenge { stored: false, .. }) => {}
            _ => return Err("wrong_phase"),
        }
        if !success {
            return Ok(self.cancel("storage"));
        }
        match self.phase.as_mut() {
            Some(Phase::WebChallenge { stored, .. }) => {
                *stored = true;
                Ok(ok(vec![]))
            }
            _ => {
                let Some(Phase::Store { message, next }) = self.phase.take() else {
                    return Err("wrong_phase");
                };
                Ok(self.machine(*next, now, vec![send(message)]))
            }
        }
    }

    fn receive(&mut self, text: &str, nonce: Option<Digest>, now: u64) -> CoreResult {
        let Some(record) = wire::parse_bounded(text, MAX_RECORD) else {
            return Ok(self.close("invalid", vec![]));
        };
        if matches!(self.phase, Some(Phase::WebChallenge { .. }))
            && record["type"] == "webChallenge"
            && nonce.is_none()
        {
            return Err("invalid_input");
        }
        let phase = self.phase.take().ok_or("wrong_phase")?;
        let reply = self.record(phase, &record, nonce, now);
        Ok(reply.unwrap_or_else(|| self.close("invalid", vec![])))
    }

    fn record(
        &mut self,
        phase: Phase,
        record: &Value,
        nonce: Option<Digest>,
        now: u64,
    ) -> Option<Value> {
        let kind = record["type"].as_str()?;
        if kind == "pairError" {
            exact(record, &["type", "code", "text"])?;
            let code = record["code"].as_str()?;
            if !matches!(
                code,
                "invalid"
                    | "replay"
                    | "refused"
                    | "forgotten"
                    | "expired"
                    | "new-code"
                    | "too-many-requests"
                    | "list-full"
                    | "changed-key"
                    | "unavailable"
            ) {
                return None;
            }
            plain(&record["text"], 256)?;
            return Some(self.close(code, vec![record.clone()]));
        }
        match (phase, kind) {
            (Phase::Admitted, "admitted") => {
                exact(record, &["type", "ticket", "level"])?;
                binary::<32>(&record["ticket"])?;
                let level = record["level"].as_str()?;
                let valid = match self.kind {
                    Kind::Browser => matches!(level, "player" | "play"),
                    Kind::Guest => level == "play",
                    #[cfg(not(target_arch = "wasm32"))]
                    Kind::App => matches!(level, "player" | "play" | "full"),
                };
                if !valid {
                    return None;
                }
                #[cfg(not(target_arch = "wasm32"))]
                if self.returning_app {
                    return Some(ok(vec![
                        json!({"type":"saveAddress", "k":encode(&self.fingerprint), "address":self.address}),
                        record.clone(),
                    ]));
                }
                Some(ok(vec![record.clone()]))
            }
            (Phase::QrChallenge(request), "qrChallenge") => {
                exact(record, &["type", "deviceId", "challenge"])?;
                let id = binary(&record["deviceId"])?;
                let challenge = binary(&record["challenge"])?;
                let (key, proof) = browser_qr(
                    &request.secret,
                    &challenge,
                    &[
                        &self.fingerprint,
                        self.address.as_bytes(),
                        &request.client,
                        &id,
                        request.name.as_bytes(),
                        &request.nonce,
                        &challenge,
                    ],
                )?;
                let credential = Credential { id, key };
                let save = self.web_save(&credential);
                let message = json!({"type":"qrProof", "deviceId":record["deviceId"], "proof":encode(&proof)});
                let next = Phase::WebChallenge {
                    credential,
                    stored: true,
                    prior: Some(PriorChallenge {
                        host: challenge,
                        device: request.nonce,
                    }),
                };
                Some(self.machine(
                    Phase::Store {
                        message,
                        next: Box::new(next),
                    },
                    now,
                    vec![save],
                ))
            }
            (Phase::NameWaiting, "waiting") => {
                exact(record, &["type", "expiresMs"])?;
                let remaining = self.cap_human(&record["expiresMs"], now)?;
                self.phase = Some(Phase::WebKey);
                Some(ok(vec![json!({"type":"waiting", "expiresMs":remaining})]))
            }
            (Phase::WebKey, "webKey") => {
                exact(record, &["type", "deviceId", "key"])?;
                let credential = Credential {
                    id: binary(&record["deviceId"])?,
                    key: binary(&record["key"])?,
                };
                let save = self.web_save(&credential);
                Some(self.machine(
                    Phase::WebChallenge {
                        credential,
                        stored: false,
                        prior: None,
                    },
                    now,
                    vec![save],
                ))
            }
            (
                Phase::WebChallenge {
                    credential,
                    stored,
                    prior,
                },
                "webChallenge",
            ) => {
                exact(record, &["type", "deviceId", "challenge"])?;
                let id: Id = binary(&record["deviceId"])?;
                let challenge: Digest = binary(&record["challenge"])?;
                let nonce = nonce?;
                if id != credential.id
                    || prior.is_some_and(|prior| {
                        equal(&prior.host, &challenge) || equal(&prior.device, &nonce)
                    })
                {
                    return None;
                }
                let proof = browser_proof(
                    &credential.key,
                    &[
                        &self.fingerprint,
                        self.address.as_bytes(),
                        &id,
                        &challenge,
                        &nonce,
                    ],
                )?;
                let message = json!({"type":"webProof", "deviceId":record["deviceId"], "nonce":encode(&nonce), "proof":encode(&proof)});
                if stored {
                    Some(self.machine(Phase::Admitted, now, vec![send(message)]))
                } else {
                    Some(self.machine(
                        Phase::Store {
                            message,
                            next: Box::new(Phase::Admitted),
                        },
                        now,
                        vec![],
                    ))
                }
            }
            #[cfg(not(target_arch = "wasm32"))]
            (Phase::Native(phase), _) => native::record(self, phase, record, now),
            _ => None,
        }
    }

    fn web_save(&self, credential: &Credential) -> Value {
        json!({"type":"save", "k":encode(&self.fingerprint), "deviceId":encode(&credential.id), "key":encode(&credential.key)})
    }
}
