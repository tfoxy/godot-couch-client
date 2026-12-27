//! The datagrams between a client and a host, as `docs/discovery.md` defines them. A decoder
//! refuses what the client's codec refuses and ignores fields it does not know.

use std::fmt::Write as _;

use serde_json::{Map, Value};

const PROBE_TYPE: &str = "couchcoop-discover";
const REPLY_TYPE: &str = "couchcoop-host";
const ANNOUNCE_TYPE: &str = "couchcoop-announce";
const TROUBLE_TYPE: &str = "couchcoop-trouble";
/// Announcements and trouble messages are shorter than 512 bytes.
const MAX_SHORT_BYTES: usize = 511;
const MAX_DEPTH: usize = 16;

/// Whether the datagram is a client's discovery probe.
pub(crate) fn is_probe(datagram: &str) -> bool {
    serde_json::from_str::<Value>(datagram).is_ok_and(|value| is(&value, PROBE_TYPE))
}

fn is(message: &Value, kind: &str) -> bool {
    message.get("t").and_then(Value::as_str) == Some(kind)
        && message.get("v").and_then(Value::as_u64) == Some(1)
}

/// The reply to a probe. The bytes are those of a .NET `Utf8JsonWriter`, which the clients have
/// been reading so far, with `id` after them.
pub(crate) fn reply(
    host: &str,
    port: u16,
    url: Option<&str>,
    name: Option<&str>,
    id: Option<&str>,
) -> String {
    let mut text = format!(r#"{{"t":"{REPLY_TYPE}","v":1,"host":"#);
    push_dotnet(&mut text, host);
    let _ = write!(text, r#","port":{port},"url":"#);
    match url {
        Some(url) => push_dotnet(&mut text, url),
        None => text.push_str("null"),
    }
    text.push_str(r#","name":"#);
    match name {
        Some(name) => push_dotnet(&mut text, name),
        None => text.push_str("null"),
    }
    if let Some(id) = id {
        text.push_str(r#","id":"#);
        push_dotnet(&mut text, id);
    }
    text.push('}');
    text
}

/// A string as `System.Text.Json` writes it by default: everything outside printable ASCII, and
/// the characters that mean something in HTML, as `\u` escapes of UTF-16 code units.
fn push_dotnet(text: &mut String, value: &str) {
    text.push('"');
    for character in value.chars() {
        match character {
            '\\' => text.push_str(r"\\"),
            '\u{8}' => text.push_str(r"\b"),
            '\t' => text.push_str(r"\t"),
            '\n' => text.push_str(r"\n"),
            '\u{c}' => text.push_str(r"\f"),
            '\r' => text.push_str(r"\r"),
            '"' | '&' | '\'' | '+' | '<' | '>' | '`' => escape(text, character),
            ' '..='~' => text.push(character),
            _ => escape(text, character),
        }
    }
    text.push('"');
}

fn escape(text: &mut String, character: char) {
    for unit in character.encode_utf16(&mut [0; 2]) {
        let _ = write!(text, r"\u{unit:04X}");
    }
}

/// The announcement of a host. A name that would make it 512 bytes or longer is cut at a
/// character, and NUL, which readers refuse, is left out of it. `None` when `host` alone is too
/// long.
pub(crate) fn announcement(id: &str, host: &str, port: u16, name: &str) -> Option<String> {
    let quoted = |text: &str| Value::from(text).to_string();
    let head = format!(
        r#"{{"t":"{ANNOUNCE_TYPE}","v":1,"id":{},"host":{},"port":{port},"name":"#,
        quoted(id),
        quoted(host)
    );
    let mut name: String = name.chars().filter(|&c| c != '\0').collect();
    loop {
        let text = format!("{head}{}}}", quoted(&name));
        if text.len() <= MAX_SHORT_BYTES {
            return Some(text);
        }
        name.pop()?;
    }
}

/// What a client says of a connection that failed.
#[derive(Debug, PartialEq)]
pub(crate) struct Trouble {
    pub id: String,
    pub port: u16,
    /// `timeout` or `refused`.
    pub code: &'static str,
}

pub(crate) fn trouble(datagram: &[u8]) -> Option<Trouble> {
    let message = message(datagram, TROUBLE_TYPE, MAX_SHORT_BYTES)?;
    let code = message.get("code")?.as_str()?;
    Some(Trouble {
        id: id(message.get("id"))?.to_owned(),
        port: port(message.get("port"))?,
        code: ["timeout", "refused"]
            .into_iter()
            .find(|&known| known == code)?,
    })
}

/// The object in a datagram of `kind` and version 1.
fn message(datagram: &[u8], kind: &str, limit: usize) -> Option<Map<String, Value>> {
    if datagram.len() > limit {
        return None;
    }
    let value: Value = serde_json::from_slice(datagram).ok()?;
    if !is(&value, kind) || !plain(&value, 0) {
        return None;
    }
    match value {
        Value::Object(message) => Some(message),
        _ => None,
    }
}

/// No NUL in any text, and at most 16 objects or arrays inside one another.
fn plain(value: &Value, depth: usize) -> bool {
    match value {
        Value::String(text) => !text.contains('\0'),
        Value::Array(items) => depth < MAX_DEPTH && items.iter().all(|item| plain(item, depth + 1)),
        Value::Object(members) => {
            depth < MAX_DEPTH
                && members
                    .iter()
                    .all(|(name, item)| !name.contains('\0') && plain(item, depth + 1))
        }
        _ => true,
    }
}

/// An integer from 1 to 65535, written without a decimal point or exponent.
fn port(value: Option<&Value>) -> Option<u16> {
    u16::try_from(value?.as_u64()?)
        .ok()
        .filter(|&port| port != 0)
}

/// A host's identifier: 32 lowercase hexadecimal digits.
pub(crate) fn id(value: Option<&Value>) -> Option<&str> {
    value?
        .as_str()
        .filter(|id| id.len() == 32 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')))
}

/// Only the tests read announcements and replies, which a host sends: they hold what it writes to
/// the shared vectors.
#[cfg(test)]
pub(crate) mod tests;
