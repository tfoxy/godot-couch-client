//! `rank`, `addresses` and `join_link` through the C interface.

use std::net::Ipv4Addr;
use std::path::Path;

use couch_host_core::*;
use serde_json::{json, Value};

/// A holder of its own, released when dropped.
struct Holder(u64);

impl Holder {
    fn new() -> Self {
        let mut handle = 0;
        assert_eq!(unsafe { couch_host_acquire(ABI_VERSION, &mut handle) }, OK);
        Self(handle)
    }

    fn call(&self, request: &Value) -> Result<Value, i32> {
        let request = request.to_string();
        let (mut text, mut length) = (std::ptr::null_mut(), 0);
        let status = unsafe {
            couch_host_call(
                self.0,
                request.as_ptr(),
                request.len(),
                &mut text,
                &mut length,
            )
        };
        if status != OK {
            return Err(status);
        }
        let value =
            serde_json::from_slice(unsafe { std::slice::from_raw_parts(text, length) }).unwrap();
        unsafe { couch_host_free(text, length) };
        Ok(value)
    }
}

impl Drop for Holder {
    fn drop(&mut self) {
        couch_host_release(self.0);
    }
}

#[test]
fn rank_gives_the_order_and_the_scores_of_the_vectors() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../docs/vectors/net/adapters.json");
    let vectors: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    let cases = vectors["cases"].as_object().unwrap();
    assert!(cases.len() >= 23, "{} cases", cases.len());
    let holder = Holder::new();
    for (name, case) in cases {
        let answer = holder.call(&json!({"rank": {"adapters": case["adapters"]}}));
        assert_eq!(answer, Ok(json!({"addresses": case["expected"]})), "{name}");
    }
}

#[test]
fn the_addresses_of_this_pc_need_no_start() {
    let holder = Holder::new();
    let answer = holder.call(&json!({"addresses": {}})).unwrap();
    assert!(answer.get("error").is_none(), "{answer}");
    let mut best = u64::MAX;
    for entry in answer["addresses"].as_array().unwrap() {
        let address: Ipv4Addr = entry["address"].as_str().unwrap().parse().unwrap();
        assert!(
            !address.is_loopback() && !address.is_unspecified(),
            "{entry}"
        );
        assert!(!entry["adapter"].as_str().unwrap().is_empty(), "{entry}");
        assert_eq!(entry["private"], address.is_private(), "{entry}");
        let score = entry["score"].as_u64().unwrap();
        assert!(score <= best, "best first: {answer}");
        best = score;
    }
}

#[test]
fn a_join_link_needs_no_start_and_lists_only_private_addresses() {
    let holder = Holder::new();
    let answer = holder
        .call(&json!({"join_link": {"address": "192.0.2.1", "port": 13337}}))
        .unwrap();
    let link = answer["link"].as_str().unwrap();
    let list = link.strip_prefix("http://192.0.2.1:13337/").unwrap();
    if !list.is_empty() {
        let addresses: Vec<&str> = list.strip_prefix("#a=").unwrap().split(',').collect();
        assert!((1..=3).contains(&addresses.len()), "{link}");
        for address in addresses {
            assert!(address.parse::<Ipv4Addr>().unwrap().is_private(), "{link}");
        }
    }
}

#[test]
fn requests_that_are_not_understood_are_refused() {
    let holder = Holder::new();
    let requests = [
        json!({"addresses": null}),
        json!({"rank": {}}),
        json!({"rank": {"adapters": [{}]}}),
        json!({"join_link": {"address": "192.168.1.5"}}),
        json!({"join_link": {"address": "192.168.1.5", "port": 0}}),
        json!({"join_link": {"address": "192.168.1.5", "port": 65536}}),
        json!({"join_link": {"address": "a/b", "port": 13337}}),
    ];
    for request in requests {
        assert_eq!(holder.call(&request), Err(E_REQUEST), "{request}");
    }
}
