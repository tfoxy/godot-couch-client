//! Native enrollment on the caller's pinned TLS socket.
use super::{
    bytes::{decode, framed_hash, hash},
    *,
};

pub(super) enum Phase {
    Key,
    Challenge(Digits),
    Compare(Comparison),
    Answer(Consent),
}

pub(super) struct Digits {
    name: String,
    nonce: Digest,
    secret: Digest,
    claim: Digest,
}

pub(super) struct Comparison {
    session: Id,
    secret: Digest,
    digits: String,
}

pub(super) struct Consent {
    session: Id,
    secret: Digest,
    shown_ms: u64,
    local_yes: bool,
    host_yes: bool,
}

// Check a canonical, definite DER length and consume exactly one TLV. The TLS
// implementation validates the X.509 contents; we reject text and concatenated
// certificates before handing these bytes to it as a trust anchor.
fn der_value<'a>(bytes: &mut &'a [u8], tag: u8) -> Option<&'a [u8]> {
    if bytes.first() != Some(&tag) {
        return None;
    }
    let first = *bytes.get(1)?;
    let (length, start) = if first < 128 {
        (usize::from(first), 2)
    } else {
        let count = usize::from(first & 127);
        if !(1..=2).contains(&count) || *bytes.get(2)? == 0 {
            return None;
        }
        let length = bytes
            .get(2..2 + count)?
            .iter()
            .fold(0usize, |n, b| n * 256 + usize::from(*b));
        if length < 128 {
            return None;
        }
        (length, 2 + count)
    };
    let value = bytes.get(start..start + length)?;
    *bytes = bytes.get(start + length..)?;
    Some(value)
}

fn certificate(value: &Value) -> Option<Vec<u8>> {
    let der = decode(value, 4096)?;
    let mut body = der.as_slice();
    let mut envelope = der_value(&mut body, 0x30)?;
    if !body.is_empty() {
        return None;
    }
    let tbs = der_value(&mut envelope, 0x30)?;
    let signature_algorithm = der_value(&mut envelope, 0x30)?;
    let signature = der_value(&mut envelope, 0x03)?;
    if tbs.is_empty()
        || signature_algorithm.is_empty()
        || signature.len() < 2
        || signature[0] != 0
        || !envelope.is_empty()
    {
        return None;
    }
    Some(der)
}

pub(crate) fn native_call(method: &str, input: &Object) -> CoreResult {
    if method == "pairing_prefix" {
        if input.len() != 1 {
            return Err("invalid_input");
        }
        let admission = get_binary::<32>(input, "admission").ok_or("invalid_input")?;
        return Ok(
            json!({"ok":true, "prefix":encode(&framed_hash("wt-prefix", &[&admission])[..16])}),
        );
    }
    let value = input.get("certificate").ok_or("invalid_input")?;
    let der = certificate(value).ok_or("invalid_certificate")?;
    let fingerprint = hash(&der);
    if let Some(expected) = input.get("k") {
        if input.len() != 2 {
            return Err("invalid_input");
        }
        let expected = binary::<32>(expected).ok_or("invalid_input")?;
        if !equal(&fingerprint, &expected) {
            return Err("changed-key");
        }
    } else if input.len() != 1 {
        return Err("invalid_input");
    }
    Ok(json!({"ok":true, "k":encode(&fingerprint)}))
}

pub(super) fn start(
    pairing: &mut Pairing,
    mode: &str,
    input: &Object,
) -> Result<(super::Phase, Value), &'static str> {
    let common = ["certificate", "k", "address", "tlsVerified"];
    let extra: &[&str] = match mode {
        "appQr" => &["expectedK", "clientId", "requestId", "name", "s"],
        "appProof" => &["expectedK", "deviceId", "secret"],
        "digits" => &["clientId", "requestId", "name", "nonce", "claimSecret"],
        _ => return Err("invalid_input"),
    };
    fields(input, &[common.as_slice(), extra].concat()).ok_or("invalid_input")?;
    let der = certificate(&input["certificate"]).ok_or("invalid_certificate")?;
    let fingerprint = hash(&der);
    let offer = get_binary::<32>(input, "k").ok_or("invalid_input")?;
    if !equal(&fingerprint, &offer) {
        return Err("changed-key");
    }
    if mode != "digits" {
        let expected = get_binary::<32>(input, "expectedK").ok_or("invalid_input")?;
        if !equal(&fingerprint, &expected) {
            return Err("changed-key");
        }
    }
    if input["tlsVerified"] != true {
        return Err("changed-key");
    }
    let address = input["address"]
        .as_str()
        .filter(|s| address::valid(s))
        .ok_or("invalid_input")?;
    pairing.address = address.to_owned();
    pairing.fingerprint = fingerprint;
    pairing.certificate = input["certificate"].clone();
    if mode == "appProof" {
        pairing.returning_app = true;
        get_binary::<16>(input, "deviceId").ok_or("invalid_input")?;
        get_binary::<32>(input, "secret").ok_or("invalid_input")?;
        return Ok((
            super::Phase::Admitted,
            json!({"type":mode, "deviceId":input["deviceId"], "secret":input["secret"]}),
        ));
    }
    get_binary::<16>(input, "clientId").ok_or("invalid_input")?;
    get_binary::<16>(input, "requestId").ok_or("invalid_input")?;
    let name = name(input).ok_or("invalid_input")?;
    let mut message = json!({"type":mode, "clientId":input["clientId"], "requestId":input["requestId"], "name":name});
    let phase = if mode == "appQr" {
        get_binary::<16>(input, "s").ok_or("invalid_input")?;
        message["s"] = input["s"].clone();
        Phase::Key
    } else {
        let secret = get_binary::<32>(input, "claimSecret").ok_or("invalid_input")?;
        let nonce = get_binary::<32>(input, "nonce").ok_or("invalid_input")?;
        let claim = framed_hash("claim", &[&secret]);
        let commit = framed_hash("commit", &[&nonce, &claim, name.as_bytes(), &fingerprint]);
        message["claim"] = encode(&claim).into();
        message["commit"] = encode(&commit).into();
        Phase::Challenge(Digits {
            name: name.to_owned(),
            nonce,
            secret,
            claim,
        })
    };
    Ok((super::Phase::Native(phase), message))
}

fn claim_device(pairing: &mut Pairing, consent: Consent, now: u64) -> Value {
    let message = json!({"type":"claimDevice", "session":encode(&consent.session), "claimSecret":encode(&consent.secret)});
    pairing.machine(super::Phase::Native(Phase::Key), now, vec![send(message)])
}

pub(super) fn answer(pairing: &mut Pairing, yes: bool, now: u64) -> CoreResult {
    let Some(super::Phase::Native(Phase::Answer(consent))) = pairing.phase.as_mut() else {
        return Err("wrong_phase");
    };
    if now - consent.shown_ms < 500 || consent.local_yes {
        return Ok(ok(vec![]));
    }
    if !yes {
        return Ok(pairing.cancel("cancelled"));
    }
    consent.local_yes = true;
    if !consent.host_yes {
        return Ok(ok(vec![]));
    }
    let Some(super::Phase::Native(Phase::Answer(consent))) = pairing.phase.take() else {
        return Err("wrong_phase");
    };
    Ok(claim_device(pairing, consent, now))
}

pub(super) fn record(
    pairing: &mut Pairing,
    phase: Phase,
    record: &Value,
    now: u64,
) -> Option<Value> {
    match (phase, record["type"].as_str()?) {
        (Phase::Challenge(digits), "digitsChallenge") => {
            exact(record, &["type", "session", "challenge", "expiresMs"])?;
            let session = binary::<16>(&record["session"])?;
            let challenge = binary::<32>(&record["challenge"])?;
            pairing.cap_human(&record["expiresMs"], now)?;
            let code = framed_hash(
                "code",
                &[
                    &session,
                    &pairing.fingerprint,
                    &digits.claim,
                    digits.name.as_bytes(),
                    &challenge,
                    &digits.nonce,
                ],
            );
            let number = u64::from_be_bytes(code[..8].try_into().ok()?) % 1_000_000;
            let digits_text = format!("{:03} {:03}", number / 1000, number % 1000);
            let reveal = json!({"type":"reveal", "session":record["session"], "nonce":encode(&digits.nonce)});
            let comparison = Comparison {
                session,
                secret: digits.secret,
                digits: digits_text,
            };
            let reply = pairing.machine(
                super::Phase::Native(Phase::Compare(comparison)),
                now,
                vec![send(reveal)],
            );
            pairing.deadline = pairing.deadline.min(pairing.human_end);
            Some(reply)
        }
        (Phase::Compare(comparison), "compare") => {
            exact(record, &["type", "session", "expiresMs"])?;
            if binary::<16>(&record["session"])? != comparison.session {
                return None;
            }
            let remaining = pairing.cap_human(&record["expiresMs"], now)?;
            pairing.phase = Some(super::Phase::Native(Phase::Answer(Consent {
                session: comparison.session,
                secret: comparison.secret,
                shown_ms: now,
                local_yes: false,
                host_yes: false,
            })));
            Some(ok(vec![
                json!({"type":"compare", "digits":comparison.digits, "expiresMs":remaining}),
            ]))
        }
        (Phase::Answer(mut consent), "claimReady") => {
            exact(record, &["type", "session", "expiresMs"])?;
            if consent.host_yes || binary::<16>(&record["session"])? != consent.session {
                return None;
            }
            pairing.cap_human(&record["expiresMs"], now)?;
            consent.host_yes = true;
            if consent.local_yes {
                Some(claim_device(pairing, consent, now))
            } else {
                pairing.phase = Some(super::Phase::Native(Phase::Answer(consent)));
                Some(ok(vec![]))
            }
        }
        (Phase::Key, "appKey") => {
            exact(record, &["type", "deviceId", "secret"])?;
            binary::<16>(&record["deviceId"])?;
            binary::<32>(&record["secret"])?;
            let save = json!({"type":"save", "certificate":pairing.certificate, "k":encode(&pairing.fingerprint), "address":pairing.address, "deviceId":record["deviceId"], "secret":record["secret"]});
            let message = json!({"type":"appProof", "deviceId":record["deviceId"], "secret":record["secret"]});
            Some(pairing.machine(
                super::Phase::Store {
                    message,
                    next: Box::new(super::Phase::Admitted),
                },
                now,
                vec![save],
            ))
        }
        _ => None,
    }
}
