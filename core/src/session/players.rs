//! The host's snapshot of places a player can join.
use super::{exact, id, number, plain, wire, Object};
use crate::{required, CoreResult};
use serde_json::{json, Value};
use std::collections::BTreeSet;

const MAX_BYTES: usize = 65536;
const ICON_PREFIX: &str = "/client/session/";

fn icon_path(value: &Value) -> Option<()> {
    let path = plain(value, 2048)?;
    let suffix = path.strip_prefix(ICON_PREFIX)?;
    // Check the decoded path too: URL escapes can hide a forbidden segment.
    let mut bytes = suffix.bytes();
    let mut decoded = Vec::with_capacity(suffix.len());
    while let Some(byte) = bytes.next() {
        decoded.push(if byte == b'%' {
            let high = (bytes.next()? as char).to_digit(16)?;
            let low = (bytes.next()? as char).to_digit(16)?;
            (16 * high + low) as u8
        } else {
            byte
        });
    }
    let decoded = std::str::from_utf8(&decoded).ok()?;
    let another_escape = decoded.as_bytes().windows(3).any(|bytes| {
        bytes[0] == b'%' && bytes[1].is_ascii_hexdigit() && bytes[2].is_ascii_hexdigit()
    });
    (!decoded.is_empty()
        && !decoded.chars().any(char::is_control)
        && !decoded.contains("..")
        && !decoded.contains(['?', '#', '\\'])
        && !another_escape)
        .then_some(())
}

fn parse(text: &str) -> Option<Value> {
    let list = wire::parse_bounded(text, MAX_BYTES)?;
    exact(&list, &["revision", "nameEntry", "players"])?;
    number(&list["revision"])?;
    list["nameEntry"].as_bool()?;
    let mut seen = BTreeSet::new();
    for player in list["players"].as_array()? {
        let mut fields = vec!["id", "name", "devices", "joinable"];
        seen.insert(id(&player["id"])?).then_some(())?;
        plain(&player["name"], 256)?;
        (number(&player["devices"])? <= 64).then_some(())?;
        player["joinable"].as_bool()?;
        if let Some(host) = player.get("host") {
            host.as_bool()?;
            fields.push("host");
        }
        if let Some(icon) = player.get("icon") {
            icon_path(icon)?;
            fields.push("icon");
        }
        if let Some(reason) = player.get("reason") {
            plain(reason, 256)?;
            fields.push("reason");
        }
        exact(player, &fields)?;
    }
    Some(list)
}

pub(crate) fn call(input: &Object) -> CoreResult {
    let text = required(input, "text")?.as_str().ok_or("invalid_input")?;
    let Some(mut list) = parse(text) else {
        return Ok(json!({"error":"invalid_players","text":"Invalid player list."}));
    };
    list["ok"] = true.into();
    Ok(list)
}
