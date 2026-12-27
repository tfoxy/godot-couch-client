//! The addresses of this PC, best first, one line each in the form of a mod's start log, through
//! the C interface.
//!   usage: cargo run --manifest-path host/Cargo.toml -p couch-host-core --example addresses

use couch_host_core::*;
use serde_json::Value;

fn main() {
    let request = br#"{"addresses":{}}"#;
    let (mut handle, mut text, mut length) = (0, std::ptr::null_mut(), 0);
    // SAFETY: the pointers are this function's own, and the answer is read before it is freed.
    let answer: Value = unsafe {
        assert_eq!(couch_host_acquire(ABI_VERSION, &mut handle), OK);
        let status = couch_host_call(
            handle,
            request.as_ptr(),
            request.len(),
            &mut text,
            &mut length,
        );
        assert_eq!(status, OK);
        let answer = serde_json::from_slice(std::slice::from_raw_parts(text, length));
        couch_host_free(text, length);
        couch_host_release(handle);
        answer.expect("the answer is JSON")
    };
    if let Some(error) = answer["error"].as_str() {
        println!("error: {error}");
    }
    for entry in answer["addresses"].as_array().into_iter().flatten() {
        let word = |name: &str| entry[name].as_str().unwrap_or_default();
        let score = entry["score"].as_u64().unwrap_or_default();
        // The score's bit of 4 says that the range is not a penalised one.
        let range = match (score & 4 != 0, entry["private"] == true) {
            (false, _) => "penalised",
            (true, true) => "rfc1918",
            (true, false) => "public",
        };
        println!(
            "{} if={} type={} score={score} gw={} tier={} range={range} origin={} virtual={}",
            word("address"),
            word("adapter"),
            word("type"),
            u8::from(entry["gateway"] == true),
            match word("kind") {
                "ethernet" => 2,
                "wifi" => 1,
                _ => 0,
            },
            word("origin"),
            match word("virtual") {
                "os" => "os",
                "name" => "desc",
                _ => "0",
            },
        );
    }
}
