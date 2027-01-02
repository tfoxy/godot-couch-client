use super::{exact, id, known_refusal_code, lower_hex, number, pairing, plain, wire, Object};
use serde_json::{json, Value};
use std::collections::BTreeSet;
use std::net::{Ipv4Addr, Ipv6Addr};

pub(super) const TIERS: [&str; 3] = ["C", "B", "A"];
/// The session minor this client speaks. A higher offer negotiates down to it.
pub(super) const MINOR: u32 = 1;

pub(super) fn tier(v: &Value) -> Option<usize> {
    TIERS.iter().position(|t| v == t)
}

fn ids(values: &Value) -> Option<BTreeSet<&str>> {
    let array = values.as_array()?;
    let set: BTreeSet<_> = array.iter().map(id).collect::<Option<_>>()?;
    (array.len() <= wire::LIMIT && set.len() == array.len()).then_some(set)
}

// Keep the host's spelling for an exact match on join. Unknown languages
// are fine, but tags must be usable as one unescaped query value.
fn valid_languages(value: &Value) -> bool {
    let Some(tags) = value.as_array() else {
        return false;
    };
    let mut seen = BTreeSet::new();
    !tags.is_empty()
        && tags.len() <= wire::LIMIT
        && tags.iter().all(|tag| {
            let Some(tag) = tag.as_str() else {
                return false;
            };
            let mut parts = tag.split('-');
            let primary = parts.next().unwrap_or_default();
            tag.len() <= 64
                && (2..=8).contains(&primary.len())
                && primary.bytes().all(|b| b.is_ascii_alphabetic())
                && parts.all(|s| {
                    (1..=8).contains(&s.len()) && s.bytes().all(|b| b.is_ascii_alphanumeric())
                })
                && seen.insert(tag.to_ascii_lowercase())
        })
}

// Every known field must be present. Others are accepted only with a minor.
fn record(v: &Value, fields: &[&str], tolerant: bool) -> Option<()> {
    if !tolerant {
        return exact(v, fields);
    }
    let map = v.as_object()?;
    fields.iter().all(|k| map.contains_key(*k)).then_some(())
}

fn keep(v: &mut Value, fields: &[&str]) -> Option<()> {
    v.as_object_mut()?
        .retain(|key, _| fields.contains(&key.as_str()));
    Some(())
}

/// Validate one offered layer and return its known fields.
fn layer(
    v: &Value,
    index: usize,
    installed: &BTreeSet<&str>,
    seen: &mut BTreeSet<String>,
    tolerant: bool,
) -> Option<Value> {
    let mut fields = vec!["layer", "features", "fallback", "requires"];
    if index > 0 {
        let version = if index == 1 { "schema" } else { "abi" };
        fields.extend([version, "bytes", "sha256"]);
        let max = if index == 1 { 65536 } else { 524288 };
        let digest = v["sha256"].as_str()?;
        if number(&v[version])? != 1
            || !(1..=max).contains(&number(&v["bytes"])?)
            || !lower_hex(digest, 64)
        {
            return None;
        }
    }
    record(v, &fields, tolerant)?;
    if tier(&v["layer"])? != index || !ids(&v["requires"])?.is_subset(installed) {
        return None;
    }
    plain(&v["fallback"], 256)?;
    let features = v["features"].as_array()?;
    for feature in features {
        record(feature, &["id", "label"], tolerant)?;
        plain(&feature["label"], 256)?;
        if !seen.insert(id(&feature["id"])?.to_owned()) {
            return None;
        }
    }
    if features.is_empty() {
        return None;
    }
    let mut known = v.clone();
    keep(&mut known, &fields)?;
    for feature in known["features"].as_array_mut()? {
        keep(feature, &["id", "label"])?;
    }
    Some(known)
}

// An optional minor 1 switch of the offer. Without a minor it is unknown, so
// `record` refuses it.
fn switch<'a>(
    offer: &Value,
    name: &'a str,
    tolerant: bool,
    fields: &mut Vec<&'a str>,
) -> Result<bool, &'static str> {
    match offer.get(name) {
        Some(v) if tolerant => {
            fields.push(name);
            v.as_bool().ok_or("invalid_offer")
        }
        _ => Ok(false),
    }
}

pub(super) enum Negotiated {
    Ready(usize, Value),
    Refused(Value),
}

// This is a path on the offering host, never a URL or a network-path reference.
fn copy_other_page(offer: &Value, reply: &mut Value) {
    if let Some(path) = offer["otherPage"].as_str() {
        if path.starts_with('/')
            && path.len() <= 65
            && !path.contains("//")
            && path
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'/'))
        {
            reply["otherPage"] = path.into();
        }
    }
}

fn secure_url(value: &Value) -> Option<&str> {
    let url = plain(value, 256 * 4)?;
    if url.chars().count() > 256 || url.chars().any(|c| c.is_whitespace() || c == '\\') {
        return None;
    }
    let authority = url
        .strip_prefix("https://")?
        .split(['/', '?', '#'])
        .next()?;
    // Check only the authority for credentials. The site link can carry a
    // second URL in its fragment.
    let port = if let Some(ipv6) = authority.strip_prefix('[') {
        let (host, suffix) = ipv6.split_once(']')?;
        host.parse::<Ipv6Addr>().ok()?;
        suffix
    } else {
        let host = authority.split(':').next()?;
        if !host.chars().any(char::is_alphanumeric)
            || !host
                .chars()
                .all(|c| c.is_alphanumeric() || matches!(c, '.' | '-' | '_'))
        {
            return None;
        }
        // A host ending in a numeric label is parsed as IPv4 by browsers.
        let last = host.strip_suffix('.').unwrap_or(host).rsplit('.').next()?;
        if !last.is_empty() && last.bytes().all(|b| b.is_ascii_digit()) {
            host.parse::<Ipv4Addr>().ok()?;
        }
        // Keep the colon for the shared port check below.
        &authority[host.len()..]
    };
    if !port.is_empty() {
        let digits = port.strip_prefix(':')?;
        if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        digits.parse::<u16>().ok()?;
    }
    Some(url)
}

fn copy_secure(offer: &Value, reply: &mut Value) {
    let mut secure = Object::new();
    for name in ["site", "address"] {
        if let Some(url) = secure_url(&offer["secure"][name]) {
            secure.insert(name.into(), url.into());
        }
    }
    if let Some(way) = plain(&offer["secure"]["way"], 64 * 4).filter(|s| s.chars().count() <= 64) {
        secure.insert("way".into(), way.into());
    }
    if !secure.is_empty() {
        reply["secure"] = secure.into();
    }
}

// Return only the v1 admission fields understood by this core, after checking
// even the method IDs that will be ignored. Unsupported versions or methods
// leave an ordinary refusal rather than starting an admission exchange.
fn reduced_pairing(value: &Value) -> Result<Option<Value>, &'static str> {
    let bad = "invalid_offer";
    record(value, &["version", "k", "gameName", "ask", "methods"], true).ok_or(bad)?;
    let version = number(&value["version"]).filter(|n| *n > 0).ok_or(bad)?;
    if !pairing::valid_digest(&value["k"]) {
        return Err(bad);
    }
    plain(&value["gameName"], 256).ok_or(bad)?;
    let ask = value["ask"].as_bool().ok_or(bad)?;
    ids(&value["methods"]).ok_or(bad)?;
    let methods: Vec<_> = value["methods"]
        .as_array()
        .ok_or(bad)?
        .iter()
        .filter(|method| match method.as_str() {
            Some("appQr" | "digits" | "webQr" | "webName") => true,
            Some("guest") => !ask,
            _ => false,
        })
        .cloned()
        .collect();
    let usable = methods.iter().any(|method| match method.as_str() {
        Some("webQr" | "webName" | "guest") => true,
        Some("appQr" | "digits") => !cfg!(target_arch = "wasm32"),
        _ => false,
    });
    if version != 1 || !usable {
        return Ok(None);
    }
    Ok(Some(
        json!({"version":version,"k":value["k"],"gameName":value["gameName"],
        "ask":ask,"methods":methods}),
    ))
}

pub(super) fn negotiate(args: &Object, ticketed: bool) -> Result<Negotiated, &'static str> {
    let installed = args.get("installed").and_then(ids).ok_or("invalid_input")?;
    let preference = match args.get("preference") {
        Some(value) => tier(value).ok_or("invalid_input")?,
        None => TIERS.len() - 1,
    };
    let offer = wire::parse(
        args.get("offer")
            .and_then(Value::as_str)
            .ok_or("invalid_input")?,
    )
    .ok_or("invalid_offer")?;
    let minor = match offer.get("minor") {
        Some(v) => Some(
            number(v)
                .filter(|n| *n > 0)
                .ok_or("invalid_offer")?
                .min(MINOR),
        ),
        None => None,
    };
    if ticketed && (minor != Some(1) || offer.get("pairing").is_some()) {
        return Err("invalid_offer");
    }
    let tolerant = minor.is_some();
    let mut fields = vec![
        "gameId",
        "sessionVersion",
        "streamVersions",
        "autoSeat",
        "hostLobby",
        "layers",
    ];
    if offer.get("settingsAnchor").is_some() {
        fields.push("settingsAnchor");
    }
    let host_shaders = switch(&offer, "hostShaders", tolerant, &mut fields)?;
    let web_transport = switch(&offer, "webTransport", tolerant, &mut fields)?;
    let audio = switch(&offer, "audio", tolerant, &mut fields)?;
    let players = switch(&offer, "players", tolerant, &mut fields)?;
    let aspect = switch(&offer, "aspect", tolerant, &mut fields)?;
    if let Some(tags) = offer.get("languages") {
        if !tolerant || !valid_languages(tags) {
            return Err("invalid_offer");
        }
    }
    record(&offer, &fields, tolerant).ok_or("invalid_offer")?;
    let game = id(&offer["gameId"]).ok_or("invalid_offer")?;
    let versions = offer["streamVersions"].as_array().ok_or("invalid_offer")?;
    if versions.iter().any(|v| !matches!(number(v), Some(1..))) {
        return Err("invalid_offer");
    }
    if number(&offer["sessionVersion"]) != Some(1)
        || !versions.iter().any(|v| number(v) == Some(24))
    {
        return Err("incompatible_version");
    }
    let auto = offer["autoSeat"].as_bool().ok_or("invalid_offer")?;
    let lobby = offer["hostLobby"].as_bool().ok_or("invalid_offer")?;
    let pairing = offer.get("pairing");
    if pairing.is_some() && (!tolerant || auto || lobby) {
        return Err("invalid_offer");
    }
    if !auto && !lobby {
        let mut reply = json!({"error":"seat_unavailable"});
        if let Some(refusal) = offer.get("refusal") {
            record(refusal, &["code", "text"], tolerant).ok_or("invalid_offer")?;
            let code = refusal["code"].as_str().ok_or("invalid_offer")?;
            let text = plain(&refusal["text"], 256).ok_or("invalid_offer")?;
            reply["text"] = text.into();
            if known_refusal_code(code) {
                reply["code"] = code.into();
            }
        }
        if let Some(value) = pairing {
            if reply["code"] != "approval-needed" {
                return Err("invalid_offer");
            }
            if let Some(pairing) = reduced_pairing(value)? {
                reply["gameId"] = game.into();
                reply["pairing"] = pairing;
            }
            return Ok(Negotiated::Refused(reply));
        }
        copy_other_page(&offer, &mut reply);
        copy_secure(&offer, &mut reply);
        return Ok(Negotiated::Refused(reply));
    }
    let layers = offer["layers"].as_array().ok_or("invalid_offer")?;
    let mut seen = BTreeSet::new();
    let available: Vec<Value> = layers
        .iter()
        .take(TIERS.len())
        .enumerate()
        .map_while(|(i, v)| layer(v, i, &installed, &mut seen, tolerant))
        .collect();
    if available.is_empty() {
        return Err("invalid_base");
    }
    let anchors = [
        "top-left",
        "top-center",
        "top-right",
        "bottom-left",
        "bottom-center",
        "bottom-right",
    ];
    let anchor = offer["settingsAnchor"]
        .as_str()
        .filter(|s| anchors.contains(s))
        .unwrap_or("top-right");
    let selected = preference.min(available.len() - 1);
    let mut result = json!({"gameId":game,"settingsAnchor":anchor,"available":&available,
        "selected":TIERS[selected],"seatMode":if auto {"auto"} else {"lobby"}});
    if let Some(minor) = minor {
        result["minor"] = minor.into();
        if let Some(tags) = offer.get("languages") {
            result["languages"] = tags.clone();
        }
        copy_other_page(&offer, &mut result);
        copy_secure(&offer, &mut result);
    }
    // Each is used when the host offers it and the shell has it.
    for (name, offered) in [
        ("hostShaders", host_shaders),
        ("webTransport", web_transport),
        ("audio", audio),
        ("players", players),
        ("aspect", aspect),
    ] {
        if offered && installed.contains(name) {
            result[name] = true.into();
        }
    }
    for name in ["dragContinuity", "streamIdentity"] {
        if selected > 0
            && installed.contains(name)
            && available[1]["features"]
                .as_array()
                .is_some_and(|features| features.iter().any(|f| f["id"] == name))
        {
            result[name] = true.into();
        }
    }
    Ok(Negotiated::Ready(selected, result))
}
