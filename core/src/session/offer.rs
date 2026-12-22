use super::{exact, id, number, plain, wire, Object};
use serde_json::{json, Value};
use std::collections::BTreeSet;

pub(super) const TIERS: [&str; 3] = ["C", "B", "A"];

pub(super) fn tier(v: &Value) -> Option<usize> {
    TIERS.iter().position(|t| v == t)
}

fn ids(values: &Value) -> Option<BTreeSet<&str>> {
    let array = values.as_array()?;
    let set: BTreeSet<_> = array.iter().map(id).collect::<Option<_>>()?;
    (array.len() <= wire::LIMIT && set.len() == array.len()).then_some(set)
}

fn layer(
    v: &Value,
    index: usize,
    installed: &BTreeSet<&str>,
    seen: &mut BTreeSet<String>,
) -> Option<()> {
    let mut fields = vec!["layer", "features", "fallback", "requires"];
    if index > 0 {
        let version = if index == 1 { "schema" } else { "abi" };
        fields.extend([version, "bytes", "sha256"]);
        let max = if index == 1 { 65536 } else { 524288 };
        let digest = v["sha256"].as_str()?;
        if number(&v[version])? != 1
            || !(1..=max).contains(&number(&v["bytes"])?)
            || digest.len() != 64
            || !digest
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        {
            return None;
        }
    }
    exact(v, &fields)?;
    if tier(&v["layer"])? != index || !ids(&v["requires"])?.is_subset(installed) {
        return None;
    }
    plain(&v["fallback"], 256)?;
    let features = v["features"].as_array()?;
    for feature in features {
        exact(feature, &["id", "label"])?;
        plain(&feature["label"], 256)?;
        if !seen.insert(id(&feature["id"])?.to_owned()) {
            return None;
        }
    }
    (!features.is_empty()).then_some(())
}

pub(super) fn negotiate(args: &Object) -> Result<(usize, Value), &'static str> {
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
    exact(&offer, &fields).ok_or("invalid_offer")?;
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
    if !auto && !lobby {
        return Err("seat_unavailable");
    }
    let layers = offer["layers"].as_array().ok_or("invalid_offer")?;
    let mut seen = BTreeSet::new();
    let available = layers
        .iter()
        .take(TIERS.len())
        .enumerate()
        .take_while(|(i, v)| layer(v, *i, &installed, &mut seen).is_some())
        .count();
    if available == 0 {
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
    let selected = preference.min(available - 1);
    let mut result = json!({"gameId":game,"settingsAnchor":anchor,"available":&layers[..available],
        "selected":TIERS[selected],"seatMode":if auto {"auto"} else {"lobby"}});
    if selected > 0
        && installed.contains("dragContinuity")
        && layers[1]["features"]
            .as_array()
            .is_some_and(|features| features.iter().any(|f| f["id"] == "dragContinuity"))
    {
        result["dragContinuity"] = true.into();
    }
    Ok((selected, result))
}
