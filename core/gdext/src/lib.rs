//! Godot binding for the shared client core.
#![deny(unsafe_code)]

mod net;
mod predictor;
mod qr;

use couch_client_core::{call, Session};
use godot::classes::{IRefCounted, RefCounted};
use godot::prelude::*;
use serde_json::Value;
use std::sync::atomic::{AtomicI64, Ordering};

static LIVE_SESSIONS: AtomicI64 = AtomicI64::new(0);

#[derive(GodotClass)]
#[class(base = RefCounted)]
struct CouchCore {
    session: Session,
}

#[godot_api]
impl IRefCounted for CouchCore {
    fn init(_base: Base<RefCounted>) -> Self {
        LIVE_SESSIONS.fetch_add(1, Ordering::Relaxed);
        Self {
            session: Session::new(),
        }
    }
}

#[godot_api]
impl CouchCore {
    #[func]
    fn call_json(&mut self, name: String, json: String) -> String {
        match name.as_str() {
            "validate_settings" | "validate_presets" | "resolve" | "guest_preflight"
            | "guest_snapshot" | "guest_batch" | "session_players" | "pairing_certificate"
            | "pairing_prefix" => call(&name, &json),
            _ => self.session.call(&name, &json),
        }
    }

    #[func]
    fn call_value(&mut self, name: String, json: String) -> Variant {
        let reply = self.call_json(name, json);
        self.parse_json(reply)
    }

    #[func]
    fn parse_json(&self, text: String) -> Variant {
        serde_json::from_str(&text)
            .map(json_variant)
            .unwrap_or_else(|_| Variant::nil())
    }

    #[func]
    fn live_session_count() -> i64 {
        LIVE_SESSIONS.load(Ordering::Relaxed)
    }
}

// Keep binary64 values out of Godot's decimal parser, including in nested maps.
fn json_variant(value: Value) -> Variant {
    match value {
        Value::Null => Variant::nil(),
        Value::Bool(value) => value.to_variant(),
        Value::Number(number) => match number.as_i64() {
            Some(integer) => integer.to_variant(),
            None => number
                .as_f64()
                .map_or_else(Variant::nil, |n| n.to_variant()),
        },
        Value::String(value) => value.to_variant(),
        Value::Array(values) => {
            let mut array = VarArray::new();
            for value in values {
                array.push(&json_variant(value));
            }
            array.to_variant()
        }
        Value::Object(fields) => {
            let mut dictionary = VarDictionary::new();
            for (key, value) in fields {
                dictionary.set(&key.to_variant(), &json_variant(value));
            }
            dictionary.to_variant()
        }
    }
}

impl Drop for CouchCore {
    fn drop(&mut self) {
        LIVE_SESSIONS.fetch_sub(1, Ordering::Relaxed);
    }
}

// gdext requires this empty marker implementation to generate the engine entry point.
// All binding logic above uses safe Rust.
#[allow(unsafe_code)]
mod registration {
    use godot::prelude::*;

    struct CouchCoreExtension;

    #[gdextension(entry_symbol = couch_core_ext_init)]
    unsafe impl ExtensionLibrary for CouchCoreExtension {
        fn on_stage_deinit(stage: InitStage) {
            if stage == InitStage::Scene {
                super::net::shutdown();
                super::predictor::shutdown();
                super::qr::shutdown();
            }
        }
    }
}
