//! No thread and no socket without `start`, and none after the last release. This test is alone
//! in its binary, so the process's counts are its own.
#![cfg(target_os = "linux")]

use std::fs;
use std::time::{Duration, Instant};

use couch_host_core::*;

/// The process's (threads, sockets).
fn counts() -> (usize, usize) {
    let threads = fs::read_dir("/proc/self/task").unwrap().count();
    let sockets = fs::read_dir("/proc/self/fd")
        .unwrap()
        .filter_map(|entry| fs::read_link(entry.unwrap().path()).ok())
        .filter(|target| target.to_string_lossy().starts_with("socket:"))
        .count();
    (threads, sockets)
}

/// A joined thread can stay listed for a moment while the kernel removes it.
fn settle(expected: (usize, usize), when: &str) {
    let deadline = Instant::now() + Duration::from_secs(5);
    while counts() != expected {
        assert!(
            Instant::now() < deadline,
            "{when}: (threads, sockets) {:?}, expected {expected:?}",
            counts()
        );
        std::thread::yield_now();
    }
}

fn acquire() -> u64 {
    let mut handle = 0;
    assert_eq!(unsafe { couch_host_acquire(ABI_VERSION, &mut handle) }, OK);
    handle
}

fn answered(handle: u64, request: &[u8]) {
    let (mut text, mut length) = (std::ptr::null_mut(), 0);
    unsafe {
        assert_eq!(
            couch_host_call(
                handle,
                request.as_ptr(),
                request.len(),
                &mut text,
                &mut length
            ),
            OK
        );
        couch_host_free(text, length);
    }
}

/// Every function that must start nothing.
fn use_without_starting(handle: u64) {
    let requests: [&[u8]; 6] = [
        br#"{"qr":"a"}"#,
        br#"{"addresses":{}}"#,
        br#"{"join_link":{"address":"192.168.1.5","port":13337}}"#,
        br#"{"state":{}}"#,
        br#"{"connected":{"address":"192.168.1.9"}}"#,
        br#"{"announce":false}"#,
    ];
    for request in requests {
        answered(handle, request);
    }
    let (mut text, mut length) = (std::ptr::null_mut(), 0);
    unsafe {
        assert_eq!(couch_host_poll(handle, &mut text, &mut length), OK);
    }
    assert_eq!(couch_host_wait(handle, 0), OK);
    assert_eq!(couch_host_stop(handle), OK);
}

#[test]
fn only_a_started_host_has_a_thread() {
    let idle = counts();
    // One thread that sleeps, and no socket.
    let started = (idle.0 + 1, idle.1);
    for round in 0..100 {
        let (first, second) = (acquire(), acquire());
        use_without_starting(first);
        assert_eq!(counts(), idle, "before start {round}");
        assert_eq!(couch_host_start(first), OK);
        assert_eq!(counts(), started, "started {round}");
        // Without `configure` there is nothing to say, so no socket is opened. The sockets that
        // announcing opens are checked in the library's own tests, which reach no network.
        for request in [br#"{"announce":true}"#.as_slice(), br#"{"announce":false}"#] {
            answered(first, request);
            assert_eq!(counts(), started, "announcing {round}");
        }
        assert_eq!(couch_host_stop(second), OK);
        settle(idle, "after stop");
        assert_eq!(couch_host_start(second), OK);
        assert_eq!(couch_host_release(first), OK);
        assert_eq!(counts(), started, "one holder left {round}");
        assert_eq!(couch_host_release(second), OK);
        settle(idle, "after the last release");
    }
}
