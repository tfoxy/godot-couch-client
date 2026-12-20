//! Exercise the JSON boundary independently of its well-formed vectors.

use couch_client_core::{call, Session};
use serde_json::{json, Value};

const FREE: &[&str] = &["validate_settings", "validate_presets", "resolve"];
const METHODS: &[&str] = &[
    "settings_start",
    "settings_state",
    "change",
    "apply_preset",
    "begin_reconnect",
    "metrics_start",
    "metrics_stop",
    "report_frame",
    "track_ping",
    "report_ping",
    "report_tap",
    "metrics_snapshot",
    "footprint",
    "set_health_hints",
    "rank_health",
];

fn response(text: &str) -> Value {
    serde_json::from_str(text).expect("the core always returns JSON")
}

#[test]
fn malformed_json_never_panics() {
    let deep = format!("{}0{}", "[".repeat(200), "]".repeat(200));
    let examples = [
        "",
        "{",
        r#"{"patch":{"key":}}"#,
        r#"{"number":1e999}"#,
        r#"{"key":"\ud800"}"#,
        r#"{"format":3,}"#,
        r#"{"format":3}null"#,
        "[1,2",
        "NaN",
        &deep,
    ];
    let expected = json!({"error": "invalid_json"});
    for input in examples {
        let mut session = Session::new();
        for method in FREE {
            assert_eq!(response(&call(method, input)), expected, "{method}");
        }
        for method in METHODS {
            assert_eq!(response(&session.call(method, input)), expected, "{method}");
        }
    }
}

#[test]
fn invalid_edits_and_reinitialization_leave_settings_intact() {
    let mut session = Session::new();
    let start = json!({
        "format": 3,
        "settings": [{"key":"music","type":"bool","label":"Music","default":true,"applies":"live"}],
        "presets": [{"id":"quiet","label":"Quiet","values":{"music":false}}],
        "platform": "native",
        "saved": null,
    });
    let state = response(&session.call("settings_start", &start.to_string()));
    assert_eq!(state["ok"], true);
    let invalid_edits = [
        ("settings_start", r#"{"format":3}"#),
        ("apply_preset", r#"{"id":["quiet"],"confirm_host":true}"#),
        ("change", r#"{"patch":{"music":1},"confirm_host":true}"#),
        (
            "change",
            r#"{"patch":{"music":false,"extra":1},"confirm_host":true}"#,
        ),
        ("change", r#"{"patch":{"music":false},"confirm_host":null}"#),
        ("change", r#"{"patch":{"music":false}}"#),
        ("change", r#"{"patch":{"music":false},"confirm_host":true"#),
    ];
    for (method, input) in invalid_edits {
        let result = response(&session.call(method, input));
        assert!(result["error"].is_string(), "{method}: {result}");
        assert_eq!(response(&session.call("settings_state", "{}")), state);
    }
    for input in ["null", "[]", "true", "1", r#""text""#] {
        for method in METHODS {
            assert_eq!(
                response(&session.call(method, input)),
                json!({"error":"invalid_input"})
            );
        }
        for method in FREE {
            assert_eq!(
                response(&call(method, input)),
                json!({"error":"invalid_input"})
            );
        }
    }
    assert_eq!(response(&session.call("settings_state", "{}")), state);
}

#[test]
fn validation_handles_unusual_json_values() {
    let mut values = vec![
        Value::Null,
        json!(true),
        json!(0),
        json!(1.5),
        json!(""),
        json!("🕹️"),
        json!([]),
        json!({}),
        json!({"key":false}),
    ];
    let nested = json!({"type": ["bool", 17], "values": {"key":null}});
    values.push(nested);
    for value in values {
        let item = json!({"key": "quality", "type":"bool","label":"Quality","default":true});
        for field in [
            "key",
            "type",
            "label",
            "default",
            "group",
            "impact",
            "scope",
            "applies",
            "platforms",
            "help",
            "visibleWhen",
        ] {
            let mut mutated = item.clone();
            mutated[field] = value.clone();
            let input = json!({"format":3, "settings":[mutated]});
            assert!(
                response(&call("validate_settings", &input.to_string()))["ok"].is_boolean(),
                "field {field}, value {value}"
            );
        }
        let preset = json!({"id":"fast","label":"Fast","values":value});
        let input = json!({"settings":[item],"presets":[preset]});
        assert!(response(&call("validate_presets", &input.to_string()))["ok"].is_boolean());
    }
}
