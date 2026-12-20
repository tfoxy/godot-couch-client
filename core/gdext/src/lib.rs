//! Godot binding for the shared client core.
#![deny(unsafe_code)]

use couch_client_core::{call, Session};
use godot::classes::{IRefCounted, RefCounted};
use godot::prelude::*;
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
            "validate_settings" | "validate_presets" | "resolve" => call(&name, &json),
            _ => self.session.call(&name, &json),
        }
    }

    #[func]
    fn live_session_count() -> i64 {
        LIVE_SESSIONS.load(Ordering::Relaxed)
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
    unsafe impl ExtensionLibrary for CouchCoreExtension {}
}
