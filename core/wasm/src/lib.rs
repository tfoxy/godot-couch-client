//! Browser binding for the shared core's JSON interface.

use std::sync::atomic::{AtomicUsize, Ordering};
use wasm_bindgen::prelude::*;

static LIVE_SESSIONS: AtomicUsize = AtomicUsize::new(0);

#[wasm_bindgen]
pub fn call(method: &str, input: &str) -> String {
    couch_client_core::call(method, input)
}

/// One handle per pack session. Release it using the generated JS `free()` method.
#[wasm_bindgen]
pub struct Session {
    inner: couch_client_core::Session,
}

#[wasm_bindgen]
impl Session {
    #[wasm_bindgen(constructor)]
    pub fn new() -> Self {
        let inner = couch_client_core::Session::new();
        LIVE_SESSIONS.fetch_add(1, Ordering::Relaxed);
        Self { inner }
    }

    pub fn call(&mut self, method: &str, input: &str) -> String {
        self.inner.call(method, input)
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        LIVE_SESSIONS.fetch_sub(1, Ordering::Relaxed);
    }
}

/// Count live handles for lifecycle checks.
#[wasm_bindgen]
pub fn live_sessions() -> usize {
    LIVE_SESSIONS.load(Ordering::Relaxed)
}
