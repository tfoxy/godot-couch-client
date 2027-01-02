//! Pairing v1 byte encodings. All randomness comes from the caller.
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use hmac::{Hmac, KeyInit, Mac};
use serde_json::Value;
use sha2::Sha256;
use subtle::ConstantTimeEq;

pub(super) type Id = [u8; 16];
pub(super) type Digest = [u8; 32];

pub(super) fn decode(value: &Value, max: usize) -> Option<Vec<u8>> {
    let text = value.as_str()?;
    if text.len() > (max * 4).div_ceil(3) {
        return None;
    }
    let bytes = URL_SAFE_NO_PAD.decode(text).ok()?;
    (bytes.len() <= max && encode(&bytes) == text).then_some(bytes)
}

pub(super) fn binary<const N: usize>(value: &Value) -> Option<[u8; N]> {
    decode(value, N)?.try_into().ok()
}

pub(super) fn encode(bytes: &[u8]) -> String {
    URL_SAFE_NO_PAD.encode(bytes)
}

pub(super) fn equal(a: &[u8], b: &[u8]) -> bool {
    bool::from(a.ct_eq(b))
}

fn frame(label: &str, fields: &[&[u8]]) -> Vec<u8> {
    let mut framed = Vec::new();
    let prefix = b"couch-pair/1/";
    framed.extend_from_slice(&((prefix.len() + label.len()) as u16).to_be_bytes());
    framed.extend_from_slice(prefix);
    framed.extend_from_slice(label.as_bytes());
    for field in fields {
        // All field lengths have been checked before calling these functions.
        framed.extend_from_slice(&(field.len() as u16).to_be_bytes());
        framed.extend_from_slice(field);
    }
    framed
}

fn mac(key: &[u8], data: &[u8]) -> Option<Digest> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).ok()?;
    mac.update(data);
    Some(mac.finalize().into_bytes().into())
}

pub(super) fn browser_qr(
    secret: &Id,
    challenge: &Digest,
    fields: &[&[u8]],
) -> Option<(Digest, Digest)> {
    let extract = mac(challenge, secret)?;
    let mut expand = frame("browser-key", fields);
    expand.push(1);
    let key = mac(&extract, &expand)?;
    let proof = mac(&key, &frame("browser-qr", fields))?;
    Some((key, proof))
}

pub(super) fn browser_proof(key: &Digest, fields: &[&[u8]]) -> Option<Digest> {
    mac(key, &frame("browser-proof", fields))
}

#[cfg(not(target_arch = "wasm32"))]
pub(super) fn hash(bytes: &[u8]) -> Digest {
    use sha2::Digest as _;
    Sha256::digest(bytes).into()
}

#[cfg(not(target_arch = "wasm32"))]
pub(super) fn framed_hash(label: &str, fields: &[&[u8]]) -> Digest {
    hash(&frame(label, fields))
}
