//! The C interface. The host is one per process, so these tests take turns.

use std::ffi::CStr;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use couch_host_core::*;
use serde_json::{json, Value};

fn turn() -> MutexGuard<'static, ()> {
    static TURN: Mutex<()> = Mutex::new(());
    TURN.lock().unwrap_or_else(PoisonError::into_inner)
}

fn acquire() -> u64 {
    let mut handle = 0;
    assert_eq!(unsafe { couch_host_acquire(ABI_VERSION, &mut handle) }, OK);
    assert_ne!(handle, 0);
    handle
}

fn take(text: *mut u8, length: usize) -> Value {
    let value =
        serde_json::from_slice(unsafe { std::slice::from_raw_parts(text, length) }).unwrap();
    unsafe { couch_host_free(text, length) };
    value
}

fn call(handle: u64, request: &[u8]) -> Result<Value, i32> {
    // Stale values show that a failure clears both outputs.
    let mut text = std::ptr::NonNull::<u8>::dangling().as_ptr();
    let mut length = 7;
    let status = unsafe {
        couch_host_call(
            handle,
            request.as_ptr(),
            request.len(),
            &mut text,
            &mut length,
        )
    };
    if status == OK {
        Ok(take(text, length))
    } else {
        assert!(text.is_null());
        assert_eq!(length, 0);
        Err(status)
    }
}

fn poll(handle: u64) -> Result<Option<Value>, i32> {
    let mut text = std::ptr::null_mut();
    let mut length = 0;
    match unsafe { couch_host_poll(handle, &mut text, &mut length) } {
        OK if text.is_null() => Ok(None),
        OK => Ok(Some(take(text, length))),
        status => Err(status),
    }
}

/// A request of exactly `length` bytes: a valid one, padded with spaces.
fn padded(length: usize) -> Vec<u8> {
    let mut request = br#"{"qr":"a"}"#.to_vec();
    request.resize(length, b' ');
    request
}

#[test]
fn the_documented_state_matches_a_fresh_host() {
    let _turn = turn();
    let handle = acquire();
    let actual = call(handle, br#"{"state":{}}"#).unwrap();
    assert_eq!(couch_host_release(handle), OK);

    let document = include_str!("../../../docs/host-library.md").replace("\r\n", "\n");
    let (_, section) = document.split_once("\n### State\n").unwrap();
    let (_, block) = section.split_once("```json\n").unwrap();
    let (example, _) = block.split_once("\n```").unwrap();
    let mut expected: Value = serde_json::from_str(example).unwrap();
    for key in ["id", "trouble"] {
        *expected.get_mut(key).unwrap() = actual.get(key).unwrap().clone();
    }
    assert_eq!(actual, expected);
}

#[test]
fn a_call_answers_with_the_modules_of_a_code() {
    let _turn = turn();
    let handle = acquire();
    let code = call(handle, br#"{"qr":"https://example.test/"}"#).unwrap();
    let size = code["size"].as_u64().unwrap() as usize;
    assert!(size >= 21 && size % 4 == 1, "size {size}");
    let rows: Vec<&str> = code["rows"]
        .as_array()
        .unwrap()
        .iter()
        .map(|row| row.as_str().unwrap())
        .collect();
    assert_eq!(rows.len(), size);
    assert!(rows.iter().all(|row| row.len() == size));
    // The finder pattern of the top left corner.
    let corner: Vec<&str> = rows[..7].iter().map(|row| &row[..7]).collect();
    assert_eq!(
        corner,
        ["1111111", "1000001", "1011101", "1011101", "1011101", "1000001", "1111111"]
    );
    assert_eq!(couch_host_release(handle), OK);
}

#[test]
fn null_too_long_and_invalid_input_give_an_error_value() {
    let _turn = turn();
    let handle = acquire();
    let mut text = std::ptr::null_mut();
    let mut length = 0;
    let request = br#"{"qr":"a"}"#;
    unsafe {
        assert_eq!(
            couch_host_acquire(ABI_VERSION, std::ptr::null_mut()),
            E_NULL
        );
        assert_eq!(
            couch_host_call(handle, std::ptr::null(), 4, &mut text, &mut length),
            E_NULL
        );
        assert_eq!(
            couch_host_call(
                handle,
                request.as_ptr(),
                request.len(),
                std::ptr::null_mut(),
                &mut length
            ),
            E_NULL
        );
        assert_eq!(
            couch_host_call(
                handle,
                request.as_ptr(),
                request.len(),
                &mut text,
                std::ptr::null_mut()
            ),
            E_NULL
        );
        assert_eq!(
            couch_host_poll(handle, std::ptr::null_mut(), &mut length),
            E_NULL
        );
        assert_eq!(
            couch_host_poll(handle, &mut text, std::ptr::null_mut()),
            E_NULL
        );
        assert!(text.is_null());
        couch_host_free(std::ptr::null_mut(), 9);
        // A length past the limit is refused before the bytes are read.
        assert_eq!(
            couch_host_call(handle, request.as_ptr(), usize::MAX, &mut text, &mut length),
            E_TOO_LONG
        );
    }
    assert!(call(handle, &padded(MAX_JSON)).is_ok());
    assert_eq!(call(handle, &padded(MAX_JSON + 1)), Err(E_TOO_LONG));
    assert_eq!(call(handle, b"{\"qr\":\"\xff\"}"), Err(E_UTF8));
    for invalid in [
        "",
        "not json",
        "[1]",
        "{}",
        r#"{"qr":1}"#,
        r#"{"qr":"a""#,
        r#"{"qr":"a","qr2":"b"}"#,
        r#"{"qr":"a","qr":"b"}"#,
        r#"{"qr":"a","q\u0072":"b"}"#,
        r#"{"unknown":{}}"#,
        r#"{"configure":{}}"#,
        r#"{"configure":"Living room"}"#,
    ] {
        assert_eq!(
            call(handle, invalid.as_bytes()),
            Err(E_REQUEST),
            "{invalid}"
        );
    }
    // A repeated name is two members, though the second value alone would be taken.
    let valid = String::from_utf8(configure("url", Value::Null)).unwrap();
    let repeated = format!(r#"{{"configure":{{}},{}"#, &valid[1..]);
    assert_eq!(
        call(handle, repeated.as_bytes()),
        Err(E_REQUEST),
        "{repeated}"
    );
    assert_eq!(
        call(handle, "[".repeat(MAX_JSON).as_bytes()),
        Err(E_REQUEST)
    );
    // More than one code holds.
    let long = format!(r#"{{"qr":"{}"}}"#, "a".repeat(4000));
    assert_eq!(call(handle, long.as_bytes()), Err(E_TOO_LONG));
    assert_eq!(couch_host_release(handle), OK);
}

#[test]
fn another_abi_version_gets_no_instance_and_a_reason() {
    let _turn = turn();
    assert_eq!(couch_host_abi_version(), ABI_VERSION);
    for version in [0, ABI_VERSION + 1, u32::MAX] {
        let mut handle = 99;
        let status = unsafe { couch_host_acquire(version, &mut handle) };
        assert_eq!((status, handle), (E_ABI, 0));
        let reason = unsafe { CStr::from_ptr(couch_host_reason(status)) };
        assert!(reason.to_str().unwrap().contains("ABI version"));
    }
}

/// A valid `configure` with one member replaced, or removed when `value` is null.
fn configure(member: &str, value: Value) -> Vec<u8> {
    let executable = std::env::current_exe().unwrap();
    let mut facts = json!({"name": "Living room", "host": "192.168.1.5",
        "url": "http://192.168.1.5:13337/", "port": 13337, "executable": executable,
        "settings_dir": std::env::temp_dir(), "firewall": true});
    if value.is_null() {
        facts.as_object_mut().unwrap().remove(member);
    } else {
        facts[member] = value;
    }
    json!({ "configure": facts }).to_string().into_bytes()
}

#[test]
fn configure_takes_the_games_facts_and_refuses_others() {
    let _turn = turn();
    let handle = acquire();
    assert_eq!(call(handle, &configure("url", Value::Null)), Ok(json!({})));
    assert_eq!(
        call(handle, &configure("port", json!(65535))),
        Ok(json!({}))
    );
    for member in [
        "name",
        "host",
        "port",
        "executable",
        "settings_dir",
        "firewall",
    ] {
        let request = configure(member, Value::Null);
        assert_eq!(call(handle, &request), Err(E_REQUEST), "no {member}");
    }
    for (member, value) in [
        ("name", json!(1)),
        ("host", json!("")),
        ("url", json!(1)),
        ("port", json!(0)),
        ("port", json!(65536)),
        ("port", json!(13337.5)),
        ("port", json!("13337")),
        ("executable", json!("relative/game")),
        ("settings_dir", json!("")),
        ("firewall", json!("yes")),
    ] {
        let request = configure(member, value.clone());
        assert_eq!(call(handle, &request), Err(E_REQUEST), "{member} {value}");
    }
    assert_eq!(couch_host_release(handle), OK);
}

#[test]
fn each_holder_has_its_own_handle_to_one_host() {
    let _turn = turn();
    let (first, second) = (acquire(), acquire());
    assert_ne!(first, second);
    assert_eq!(couch_host_start(first), OK);
    assert_eq!(couch_host_start(second), E_STARTED);
    assert_eq!(couch_host_release(first), OK);
    // The released handle is dead for every function.
    assert_eq!(couch_host_release(first), E_HANDLE);
    assert_eq!(couch_host_start(first), E_HANDLE);
    assert_eq!(couch_host_stop(first), E_HANDLE);
    assert_eq!(poll(first), Err(E_HANDLE));
    assert_eq!(call(first, br#"{"qr":"a"}"#), Err(E_HANDLE));
    assert_eq!(couch_host_wait(first, 60_000), E_HANDLE);
    // The other one still works, on a host that is still started.
    assert_eq!(couch_host_start(second), E_STARTED);
    assert!(call(second, br#"{"qr":"a"}"#).is_ok());
    assert_eq!(poll(second), Ok(None));
    assert_eq!(couch_host_release(second), OK);
    assert_eq!(couch_host_release(second), E_HANDLE);
    // A new host, which gives no number out twice.
    let next = acquire();
    assert!(next > second);
    assert_eq!(couch_host_start(second), E_HANDLE);
    assert_eq!(couch_host_start(next), OK);
    for unknown in [0, next + 1, u64::MAX] {
        assert_eq!(couch_host_release(unknown), E_HANDLE);
        assert_eq!(couch_host_wait(unknown, 0), E_HANDLE);
    }
    assert_eq!(couch_host_release(next), OK);
}

#[test]
fn start_twice_is_an_error_and_stop_twice_is_not() {
    let _turn = turn();
    let handle = acquire();
    assert_eq!(couch_host_stop(handle), OK);
    assert_eq!(couch_host_start(handle), OK);
    assert_eq!(couch_host_start(handle), E_STARTED);
    assert_eq!(couch_host_stop(handle), OK);
    assert_eq!(couch_host_stop(handle), OK);
    assert_eq!(couch_host_start(handle), OK);
    assert_eq!(couch_host_release(handle), OK);
}

/// The status of a wait and how long it took.
fn timed_wait(handle: u64, timeout_ms: u32) -> (i32, Duration) {
    let start = Instant::now();
    let status = couch_host_wait(handle, timeout_ms);
    (status, start.elapsed())
}

#[test]
fn a_wait_ends_by_its_time() {
    let _turn = turn();
    let handle = acquire();
    assert_eq!(couch_host_wait(handle, 0), OK);
    for started in [false, true] {
        if started {
            assert_eq!(couch_host_start(handle), OK);
        }
        let (status, took) = timed_wait(handle, 50);
        assert_eq!(status, OK);
        assert!(took >= Duration::from_millis(50), "{took:?}");
        assert_eq!(poll(handle), Ok(None));
    }
    assert_eq!(couch_host_release(handle), OK);
}

#[test]
fn a_wait_ends_by_a_stop_or_a_release_on_another_thread() {
    let _turn = turn();
    let (waiting, other) = (acquire(), acquire());
    let long = Duration::from_secs(30);

    assert_eq!(couch_host_start(other), OK);
    let wait = thread::spawn(move || timed_wait(waiting, 60_000));
    assert_eq!(couch_host_stop(other), OK);
    let (status, took) = wait.join().unwrap();
    assert_eq!(status, OK);
    assert!(took < long, "stop: {took:?}");
    // The stop was told: the next wait runs its time.
    let (status, took) = timed_wait(waiting, 20);
    assert_eq!(status, OK);
    assert!(took >= Duration::from_millis(20), "{took:?}");

    let wait = thread::spawn(move || timed_wait(waiting, 60_000));
    assert_eq!(couch_host_release(waiting), OK);
    let (status, took) = wait.join().unwrap();
    assert_eq!(status, E_HANDLE);
    assert!(took < long, "release: {took:?}");
    assert_eq!(couch_host_release(other), OK);
}
