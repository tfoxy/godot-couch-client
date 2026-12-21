//! The normal browser core and optional validator are separate installed modules.
//! Only prediction loads the parser. Neither module imports host application code.

#[cfg(not(feature = "validator"))]
mod session;

#[cfg(feature = "validator")]
#[wasm_bindgen::prelude::wasm_bindgen]
pub fn call(method: &str, input: &str) -> String {
    couch_client_core::guest_call(method, input)
}
