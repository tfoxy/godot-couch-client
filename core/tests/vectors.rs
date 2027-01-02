use couch_client_core::{call, Session};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::BTreeMap;

const REPLAY_SETTINGS: bool = true;
const REPLAY_METRICS: bool = true;
const REPLAY_HEALTH: bool = true;

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Target {
    Free,
    Session,
}

#[derive(Deserialize)]
struct Call {
    target: Target,
    method: String,
    input: Value,
    expected: Value,
}

/// JSON has one number type. Rust distinguishes integer and floating-point
/// representations, so also accept numerically equal results (eg. 30 and 30.0).
fn json_equal(actual: &Value, expected: &Value) -> bool {
    match (actual, expected) {
        (Value::Number(a), Value::Number(b)) => a == b || a.as_f64() == b.as_f64(),
        (Value::Array(a), Value::Array(b)) => {
            a.len() == b.len() && a.iter().zip(b).all(|(a, b)| json_equal(a, b))
        }
        (Value::Object(a), Value::Object(b)) => {
            a.len() == b.len()
                && a.iter()
                    .all(|(key, a)| b.get(key).is_some_and(|b| json_equal(a, b)))
        }
        _ => actual == expected,
    }
}

fn replay_case(calls: &[Call]) -> Result<(), String> {
    let mut session = Session::new();
    for (index, step) in calls.iter().enumerate() {
        let input = step.input.to_string();
        let response = match step.target {
            Target::Free => call(&step.method, &input),
            Target::Session => session.call(&step.method, &input),
        };
        let actual: Value = serde_json::from_str(&response)
            .map_err(|err| format!("call {} {}: {err}", index + 1, step.method))?;
        if !json_equal(&actual, &step.expected) {
            return Err(format!(
                "call {} {}\n  expected: {}\n  actual:   {}",
                index + 1,
                step.method,
                step.expected,
                actual
            ));
        }
    }
    Ok(())
}

#[derive(Default)]
struct Results {
    passed: usize,
    failed: usize,
    pending: usize,
}

impl Results {
    fn case(&mut self, name: &str, enabled: bool, run: impl FnOnce() -> Result<(), String>) {
        if !enabled {
            self.pending += 1;
            println!("PENDING  {name}");
            return;
        }
        match run() {
            Ok(()) => {
                self.passed += 1;
                println!("PASS  {name}");
            }
            Err(error) => {
                self.failed += 1;
                eprintln!("FAIL  {name}: {error}");
            }
        }
    }

    fn finish(&self, name: &str) {
        println!(
            "{name}: {} passed, {} failed, {} pending",
            self.passed, self.failed, self.pending
        );
        assert_eq!(self.failed, 0);
    }
}

fn replay(suite: &str, contents: &str, enabled: bool) {
    let cases: BTreeMap<String, Vec<Call>> = serde_json::from_str(contents).unwrap();
    assert!(!cases.is_empty());
    let mut results = Results::default();
    for (name, calls) in cases {
        assert!(!calls.is_empty(), "empty case: {name}");
        results.case(&format!("{suite}/{name}"), enabled, || replay_case(&calls));
    }
    results.finish(suite);
}

#[test]
fn settings() {
    replay(
        "core/settings",
        include_str!("../../docs/vectors/core/settings.json"),
        REPLAY_SETTINGS,
    );
}

#[test]
fn metrics() {
    replay(
        "core/metrics",
        include_str!("../../docs/vectors/core/metrics.json"),
        REPLAY_METRICS,
    );
}

#[test]
fn health() {
    replay(
        "core/health",
        include_str!("../../docs/vectors/core/health.json"),
        REPLAY_HEALTH,
    );
}

fn free_call(method: &str, input: Value, expected: Value) -> Call {
    Call {
        target: Target::Free,
        method: method.to_owned(),
        input,
        expected,
    }
}

#[test]
fn existing_validation_vectors() {
    let v2: BTreeMap<String, Value> =
        serde_json::from_str(include_str!("../../docs/vectors/settings.json")).unwrap();
    let v3: BTreeMap<String, Value> =
        serde_json::from_str(include_str!("../../docs/vectors/settings-3.json")).unwrap();
    let mut results = Results::default();
    for (name, schema) in v2 {
        let calls = [free_call(
            "validate_settings",
            json!({"format": 2, "settings": schema}),
            json!({"ok": name == "valid"}),
        )];
        results.case(&format!("format-2/{name}"), REPLAY_SETTINGS, || {
            replay_case(&calls)
        });
    }
    for (name, vector) in v3 {
        let calls = [
            free_call(
                "validate_settings",
                json!({"format": 3, "settings": vector["settings"]}),
                json!({"ok": vector["validSettings"]}),
            ),
            free_call(
                "validate_presets",
                json!({"settings": vector["settings"], "presets": vector["presets"]}),
                json!({"ok": vector["validPresets"]}),
            ),
        ];
        results.case(&format!("format-3/{name}"), REPLAY_SETTINGS, || {
            replay_case(&calls)
        });
    }
    results.finish("existing settings validation vectors");
}

#[test]
fn session_v1() {
    replay(
        "session/v1",
        include_str!("../../docs/vectors/session/v1.json"),
        true,
    );
}

#[test]
fn session_players() {
    replay(
        "session/players",
        include_str!("../../docs/vectors/session/players.json"),
        true,
    );
}

#[test]
fn session_refused_offer() {
    replay(
        "session/refused-offer",
        include_str!("../../docs/vectors/session/refused-offer.json"),
        true,
    );
}

#[test]
fn session_other_page() {
    replay(
        "session/other-page",
        include_str!("../../docs/vectors/session/other-page.json"),
        true,
    );
}

#[test]
fn session_secure() {
    replay(
        "session/secure",
        include_str!("../../docs/vectors/session/secure.json"),
        true,
    );
}

#[test]
fn session_refusals() {
    replay(
        "session/refusals",
        include_str!("../../docs/vectors/session/refusals.json"),
        true,
    );
}

#[test]
fn session_aspect() {
    replay(
        "session/aspect",
        include_str!("../../docs/vectors/session/aspect.json"),
        true,
    );
}

#[test]
fn session_languages() {
    replay(
        "session/languages",
        include_str!("../../docs/vectors/session/languages.json"),
        true,
    );
}

#[test]
fn session_profile() {
    replay(
        "session/profile",
        include_str!("../../docs/vectors/session/profile.json"),
        true,
    );
}

#[test]
fn session_movement() {
    replay(
        "session/movement",
        include_str!("../../docs/vectors/session/movement.json"),
        true,
    );
}

#[test]
fn session_gestures() {
    replay(
        "session/gestures",
        include_str!("../../docs/vectors/session/gestures.json"),
        true,
    );
}

#[test]
fn session_predicted_drag() {
    replay(
        "session/predicted-drag",
        include_str!("../../docs/vectors/session/predicted-drag.json"),
        true,
    );
}

#[test]
fn guest_module() {
    replay(
        "session/guest-module",
        include_str!("../../docs/vectors/session/guest-module.json"),
        true,
    );
}

#[test]
fn guest_snapshot() {
    replay(
        "session/guest-snapshot",
        include_str!("../../docs/vectors/session/guest-snapshot.json"),
        true,
    );
}

#[test]
fn guest_batch() {
    replay(
        "session/guest-batch",
        include_str!("../../docs/vectors/session/guest-batch.json"),
        true,
    );
}

#[test]
fn session_same() {
    replay(
        "session/same",
        include_str!("../../docs/vectors/session/same.json"),
        true,
    );
}

#[test]
fn session_pairing() {
    replay(
        "session/pairing",
        include_str!("../../docs/vectors/session/pairing.json"),
        true,
    );
}

#[test]
fn session_pairing_offer() {
    replay(
        "session/pairing-offer",
        include_str!("../../docs/vectors/session/pairing-offer.json"),
        true,
    );
}

#[test]
fn session_pairing_session() {
    replay(
        "session/pairing-session",
        include_str!("../../docs/vectors/session/pairing-session.json"),
        true,
    );
}
