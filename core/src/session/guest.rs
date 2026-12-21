//! Predictor ABI v1. The shell retains the submitted input and private
//! bindings outside guest memory. A batch has no effects during validation.
mod module;

pub use module::{preflight, MODULE_LIMIT};

use super::{exact, id, movement::check_pose, number, Object};
use crate::{required, CoreResult};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

pub const INPUT_LIMIT: usize = 32768;
pub const OUTPUT_OFFSET: usize = INPUT_LIMIT;
pub const OUTPUT_LIMIT: usize = 8192;
pub const RESERVED: usize = OUTPUT_OFFSET + OUTPUT_LIMIT;
const ROW_LIMIT: u32 = 64;
const UNKNOWN: u32 = u32::MAX;
const TRANSFORM: u32 = 1;
const HIGHLIGHT: u32 = 4;
const RESET: u32 = 8;
const REDRAW: u32 = 16;
const OPS: u32 = TRANSFORM | 2 | HIGHLIGHT | RESET;

fn decode(value: &Value, limit: usize) -> Option<Vec<u8>> {
    let s = value.as_str()?;
    if s.len() > limit * 2 || s.len() % 2 != 0 {
        return None;
    }
    s.as_bytes()
        .chunks_exact(2)
        .map(|pair| {
            let digit = |n: u8| (n as char).to_digit(16);
            Some((digit(pair[0])? * 16 + digit(pair[1])?) as u8)
        })
        .collect()
}

fn words(bytes: &[u8]) -> Option<Vec<u32>> {
    (bytes.len() % 4 == 0).then_some(())?;
    bytes
        .chunks_exact(4)
        .map(|w| Some(u32::from_le_bytes(w.try_into().ok()?)))
        .collect()
}

fn floats<const N: usize>(src: &[u32]) -> Option<[f32; N]> {
    let row: [u32; N] = src.try_into().ok()?;
    let values = row.map(f32::from_bits);
    values.iter().all(|v| v.is_finite()).then_some(values)
}

#[derive(PartialEq)]
struct Binding<'a> {
    generation: u32,
    parent: u32,
    root: u32,
    instance: &'a str,
    visual: &'a str,
    item_generation: u32,
    ops: u32,
}

type Grants<'a> = BTreeMap<u32, Binding<'a>>;

fn bindings(value: &Value) -> Option<Grants<'_>> {
    let rows = value.as_array()?;
    (rows.len() <= ROW_LIMIT as usize).then_some(())?;
    let mut grants = BTreeMap::new();
    let mut roots = BTreeSet::new();
    let mut visuals = BTreeSet::new();
    let mut instances = BTreeSet::new();
    for row in rows {
        exact(
            row,
            &[
                "handle",
                "generation",
                "parent",
                "root",
                "instanceId",
                "visual",
                "itemGeneration",
                "ops",
            ],
        )?;
        let positive = |k: &str| number(&row[k]).filter(|&n| n != 0);
        let key = positive("handle")?;
        let binding = Binding {
            generation: positive("generation")?,
            parent: number(&row["parent"])?,
            root: positive("root")?,
            instance: id(&row["instanceId"])?,
            visual: id(&row["visual"])?,
            item_generation: positive("itemGeneration")?,
            ops: number(&row["ops"])?,
        };
        if binding.ops & !OPS != 0
            || !roots.insert(binding.root)
            || !instances.insert(binding.instance)
            || !visuals.insert(binding.visual)
            || grants.insert(key, binding).is_some()
        {
            return None;
        }
    }
    for b in grants.values() {
        let mut parent = b.parent;
        for _ in 0..grants.len() {
            if parent == 0 {
                break;
            }
            parent = grants.get(&parent)?.parent;
        }
        (parent == 0).then_some(())?;
    }
    Some(grants)
}

struct Snapshot {
    identity: [u32; 6],
    features: u32,
    bounds: BTreeMap<u32, [f32; 4]>,
}

fn snapshot(input: &[u8], grants: &Grants<'_>) -> Option<Snapshot> {
    let data = words(input)?;
    let h = data.get(..16)?;
    let identity = h[..6].try_into().ok()?;
    let features = h[9];
    if h[0] != 1
        || h[1..4].contains(&0)
        || h[5] == UNKNOWN
        || h[7..9].contains(&0)
        || features & !(OPS | REDRAW) != 0
        || h[10..14].iter().any(|&n| n > ROW_LIMIT)
        || h[14..] != [0, 0]
        || h[10] as usize != grants.len()
    {
        return None;
    }
    // Bound every count before computing offsets, including on wasm32.
    let events = 16 + 28 * h[10] as usize;
    let replies = events + 12 * h[11] as usize;
    let pictures = replies + 6 * h[12] as usize;
    (data.len() == pictures + 6 * h[13] as usize).then_some(())?;

    let mut bounds = BTreeMap::new();
    for row in data[16..events].chunks_exact(28) {
        let grant = grants.get(&row[0])?;
        if row[1..4] != [grant.generation, grant.parent, grant.root]
            || row[6] > 15
            || grant.ops & !features != 0
        {
            return None;
        }
        let rect = floats(&row[8..12])?;
        check_pose(rect, floats(&row[12..18])?)?;
        check_pose(rect, floats(&row[18..24])?)?;
        floats::<4>(&row[24..])?;
        bounds.insert(row[0], rect).is_none().then_some(())?;
    }

    // Evidence can refer to a grant that has since disappeared. None of
    // these rows confers write authority on a command.
    let mut requests = BTreeSet::new();
    let mut last = 0;
    for row in data[events..replies].chunks_exact(12) {
        if row[0] == 0
            || row[1] == 0
            || !(1..=7).contains(&row[2])
            || (row[3] != 0 && !requests.insert(row[3]))
            || (row[4] == 0) != (row[5] == 0)
            || row[6] < last
            || row[6] > h[6]
            || row[11] > 15
        {
            return None;
        }
        last = row[6];
        floats::<4>(&row[7..11])?;
    }
    requests.clear();
    for row in data[replies..pictures].chunks_exact(6) {
        if row[0] == 0
            || row[1] == 0
            || !requests.insert(row[1])
            || !(1..=7).contains(&row[2])
            || !(1..=3).contains(&row[3])
            || row[5] > h[6]
        {
            return None;
        }
    }
    for row in data[pictures..].chunks_exact(6) {
        if row[0] > h[4]
            || row[1] > h[5]
            || (row[0] == h[4] && row[1] != h[5])
            || row[2] == 0
            || row[3] == 0
            || row[4] == row[2]
        {
            return None;
        }
    }
    Some(Snapshot {
        identity,
        features,
        bounds,
    })
}

fn batch(output: &[u8], snap: &Snapshot, grants: &Grants<'_>) -> Option<Value> {
    let data = words(output)?;
    let header = data.get(..8)?;
    if header[..6] != snap.identity
        || header[6] > ROW_LIMIT
        || header[7] > 1
        || (header[7] == 1 && snap.features & REDRAW == 0)
        || data.len() != 8 + header[6] as usize * 10
    {
        return None;
    }
    let mut seen = BTreeSet::new();
    let mut commands = Vec::new();
    for row in data[8..].chunks_exact(10) {
        let handle = row[0];
        let grant = grants.get(&handle)?;
        let ops = row[2];
        let palette = row[3];
        if !seen.insert(handle)
            || grant.generation != row[1]
            || ops == 0
            || ops & !grant.ops != 0
            || (ops & RESET != 0 && ops != RESET)
            || palette > 255
            || (palette != 0) != (ops & HIGHLIGHT != 0)
        {
            return None;
        }
        let pose = floats(&row[4..])?;
        if ops & TRANSFORM == 0 && pose != [1., 0., 0., 1., 0., 0.] {
            return None;
        }
        check_pose(*snap.bounds.get(&handle)?, pose)?;
        commands.push(
            json!({"handle":handle,"generation":row[1],"ops":ops,"palette":palette,"pose":pose}),
        );
    }
    Some(json!({"ok":true,"redraw":header[7] == 1,"commands":commands}))
}

pub(crate) fn call(method: &str, args: &Object) -> CoreResult {
    if method == "guest_preflight" {
        let module = required(args, "module")?;
        if args.len() != 1 || !module.is_string() {
            return Err("invalid_input");
        }
        return Ok(json!({"ok":decode(module,MODULE_LIMIT).is_some_and(|m|preflight(&m))}));
    }
    if !matches!(method, "guest_snapshot" | "guest_batch") {
        return Err("unknown_method");
    }
    let grants = bindings(required(args, "bindings")?).ok_or("invalid_input")?;
    let input = decode(required(args, "input")?, INPUT_LIMIT).ok_or("invalid_input")?;
    let snap = snapshot(&input, &grants).ok_or("invalid_input")?;
    if method == "guest_snapshot" && args.len() == 2 {
        return Ok(json!({"ok":true}));
    }
    if method != "guest_batch" || args.len() != 4 {
        return Err("invalid_input");
    }
    let current = required(args, "current")?;
    let keys = [
        "viewGeneration",
        "layout",
        "call",
        "sequence",
        "frame",
        "bindings",
    ];
    exact(current, &keys).ok_or("invalid_input")?;
    for (k, expected) in keys.iter().zip(&snap.identity[1..]) {
        if number(&current[*k]) != Some(*expected) {
            return Err("stale_picture");
        }
    }
    if bindings(&current["bindings"]).as_ref() != Some(&grants) {
        return Err("stale_picture");
    }
    let output = decode(required(args, "output")?, OUTPUT_LIMIT).ok_or("invalid_batch")?;
    batch(&output, &snap, &grants).ok_or("invalid_batch")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn module_limit_includes_custom_sections() {
        let vectors: Value = serde_json::from_str(include_str!(
            "../../../docs/vectors/session/guest-module.json"
        ))
        .unwrap();
        let guest = decode(&vectors["conformance"][0]["input"]["module"], MODULE_LIMIT).unwrap();
        // The custom section has a one-byte tag, three-byte unsigned LEB
        // length and a zero-length UTF-8 name followed by arbitrary data.
        for length in [MODULE_LIMIT, MODULE_LIMIT + 1] {
            let mut bytes = guest.clone();
            let n = length - guest.len() - 4;
            bytes.extend([
                0,
                (n as u8 & 127) | 128,
                ((n >> 7) as u8 & 127) | 128,
                (n >> 14) as u8,
            ]);
            bytes.resize(length, 0);
            assert_eq!(preflight(&bytes), length == MODULE_LIMIT);
        }
    }
}
