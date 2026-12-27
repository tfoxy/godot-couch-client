//! The browser's QR decoder: `couch_qr::decode` as a Wasm module of its own, so that the
//! first load does not carry it.
use wasm_bindgen::prelude::*;

/// The text of a QR code in `width * height` luma bytes, row by row, or `undefined`. A panic
/// traps the module, and the caller has to start a new instance.
#[wasm_bindgen]
pub fn decode(luma: &[u8], width: u32, height: u32) -> Option<String> {
    couch_qr::decode(luma, width as usize, height as usize)
}
