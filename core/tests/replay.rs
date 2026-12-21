//! Check consistency of the shared receiver and gesture fixtures independently
//! of the platform-specific drivers that consume them.
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

fn replay() -> Value {
    serde_json::from_str(include_str!("../../docs/vectors/session/replay.json")).unwrap()
}

fn integers<const N: usize>(v: &Value) -> [i64; N] {
    let values = v.as_array().unwrap();
    assert_eq!(values.len(), N);
    std::array::from_fn(|i| values[i].as_i64().unwrap())
}

#[test]
fn transformed_picks() {
    let replay = replay();
    let movement: Value =
        serde_json::from_str(include_str!("../../docs/vectors/session/movement.json")).unwrap();
    let source = &movement["rotated descendant"][1];
    let objects = &replay["fixture"]["objects"];
    assert_eq!(objects, &source["expected"]["objects"]);
    assert_eq!(replay["fixture"]["roots"], source["input"]["roots"]);
    let cases = replay["transforms"].as_array().unwrap();
    assert!(!cases.is_empty());
    for t in cases {
        let [x, y] = integers(&t["drawn"]);
        let [dx, dy] = integers(&t["offset"]);
        let (u, v) = (x - dx, y - dy);
        assert_eq!(t["mapped"], json!([u, v]));
        let mut order = Vec::new();
        let mut hits = Vec::new();
        for obj in objects.as_array().unwrap() {
            assert_eq!(obj["group"], t["group"]);
            order.push(&obj["handle"]);
            let [a, b, c, d, e, f] = integers(&obj["pose"]);
            let det = a * d - b * c;
            assert_eq!(det.abs(), 1);
            let i = (d * (u - e) - c * (v - f)) / det;
            let j = (a * (v - f) - b * (u - e)) / det;
            let [left, top, w, h] = integers(&obj["bounds"]);
            if (left..left + w).contains(&i) && (top..top + h).contains(&j) {
                hits.push((&obj["handle"], json!([i, j])));
            }
        }
        assert_eq!(t["order"], json!(order));
        assert_eq!(hits.pop().unwrap(), (&t["pick"], t["local"].clone()));
        assert_eq!(t["submitted"], false);
    }
}

#[test]
fn gesture_edges() {
    let replay = replay();
    let cases = replay["gestures"].as_object().unwrap();
    assert!(!cases.is_empty());
    for (name, steps) in cases {
        assert!(!steps.as_array().unwrap().is_empty());
        let mut pressed = false;
        let mut releases = 0;
        let mut time = 0;
        let mut origin = [0, 0];
        for step in steps.as_array().unwrap() {
            let ms = step["ms"].as_u64().unwrap();
            assert!(ms >= time);
            time = ms;
            match step["event"].as_str().unwrap() {
                "down" => origin = integers(&step["at"]),
                "move" => {
                    let [x, y] = integers(&step["at"]);
                    assert_eq!(
                        step["drag"],
                        (x - origin[0]).pow(2) + (y - origin[1]).pow(2) > 64
                    );
                }
                "tick" if name == "peek without click" => {
                    assert_eq!(
                        step["lift"],
                        if ms < 100 {
                            json!([0, 0])
                        } else {
                            json!([0, -12])
                        }
                    );
                }
                _ => {}
            }
            if let Some(edges) = step.get("edges") {
                for edge in edges.as_array().unwrap() {
                    assert_eq!(edge, if pressed { "release" } else { "press" }, "{name}");
                    if pressed {
                        releases += 1;
                    }
                    pressed = !pressed;
                }
            }
        }
        assert!(!pressed, "{name}");
        assert_eq!(
            releases,
            match name.as_str() {
                "peek without click" | "shell priority" => 0,
                _ => 1,
            },
            "{name}"
        );
    }
}

#[test]
fn ordered_motion_and_picture_evidence() {
    let replay = replay();
    let cases = replay["prediction"].as_object().unwrap();
    assert!(!cases.is_empty());
    for steps in cases.values() {
        assert!(!steps.as_array().unwrap().is_empty());
        let mut motion = BTreeSet::new();
        let mut results = BTreeMap::new();
        let mut next = 1;
        let mut canceled = false;
        for step in steps.as_array().unwrap() {
            let id = step["requestId"].as_u64();
            match step["event"].as_str().unwrap() {
                "send" => {
                    assert_eq!(id, Some(next));
                    if step["edge"] == "motion" {
                        motion.insert(next);
                    }
                    next += 1;
                }
                "cancel" => canceled = true,
                "result" => {
                    assert!(motion.contains(&id.unwrap()));
                    assert_eq!(step["ignored"] == true, canceled);
                    if !canceled {
                        results.insert(id.unwrap(), step);
                    }
                }
                "crossing" => {
                    assert!(motion.contains(&id.unwrap()));
                    assert_eq!(
                        &step["matched"],
                        results
                            .get(&id.unwrap())
                            .map_or(&Value::Null, |r| &r["outcome"])
                    );
                }
                "picture" => {
                    let frame = step["frame"].as_u64().unwrap();
                    let expected: Vec<_> = results
                        .iter()
                        .filter_map(|(id, r)| {
                            (r["hostFrame"].as_u64().unwrap() + 1 == frame).then_some(id)
                        })
                        .collect();
                    assert_eq!(step["settled"], json!(expected));
                }
                "redraw" => {
                    assert_eq!(step["submitted"], false);
                    assert_eq!(step["settled"], json!([]));
                }
                other => panic!("unexpected event {other}"),
            }
        }
    }
}

// Pin the cross-binding calls to the shared receiver traces. In particular,
// a changed fixture, deadline or release must change the executable vectors.
#[test]
fn gesture_vectors_follow_shared_traces() {
    let trace = replay();
    let vectors: Value =
        serde_json::from_str(include_str!("../../docs/vectors/session/gestures.json")).unwrap();
    for (name, steps) in trace["gestures"].as_object().unwrap() {
        let calls = vectors[name].as_array().unwrap();
        let snapshot: Value =
            serde_json::from_str(calls[1]["input"]["text"].as_str().unwrap()).unwrap();
        assert_eq!(snapshot["objects"], trace["fixture"]["objects"]);
        assert_eq!(calls[2]["input"]["nextRoots"], trace["fixture"]["roots"]);
        for (step, call) in steps.as_array().unwrap().iter().zip(&calls[3..]) {
            assert_eq!(step["ms"], call["input"]["nowMs"], "{name}");
            if step.get("at").is_some() {
                assert_eq!(step["at"], call["input"]["event"]["at"], "{name}");
            }
            let reply = &call["expected"];
            if let Some(handle) = step.get("capture") {
                assert_eq!(handle, &reply["capture"]["handle"], "{name}");
            }
            let buttons: Vec<&str> = reply["effects"]
                .as_array()
                .unwrap()
                .iter()
                .filter_map(|e| e["action"]["pressed"].as_bool())
                .map(|pressed| if pressed { "press" } else { "release" })
                .collect();
            assert_eq!(
                json!(buttons),
                step.get("edges").cloned().unwrap_or_else(|| json!([])),
                "{name}"
            );
        }
        assert!(calls.len() >= steps.as_array().unwrap().len() + 3);
    }
    for (name, steps) in trace["prediction"].as_object().unwrap() {
        let calls = vectors[name].as_array().unwrap();
        let settled = calls
            .iter()
            .flat_map(|call| call["expected"]["settled"].as_array().into_iter().flatten())
            .map(|row| row["requestId"].clone())
            .collect::<Vec<_>>();
        let expected = steps
            .as_array()
            .unwrap()
            .iter()
            .flat_map(|step| step["settled"].as_array().into_iter().flatten().cloned())
            .collect::<Vec<_>>();
        assert_eq!(settled, expected, "{name}");
    }
}
