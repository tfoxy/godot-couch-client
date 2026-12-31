//! What the C interface cannot show from outside. The host is one per process, so these tests
//! take turns.

use std::path::Path;

use serde_json::Value;

use super::*;
use crate::announce::fake::{adapter, FakeNet};
use crate::codec::tests::read_reply;

mod firewall;

fn turn() -> MutexGuard<'static, ()> {
    static TURN: Mutex<()> = Mutex::new(());
    TURN.lock().unwrap_or_else(PoisonError::into_inner)
}

fn acquire() -> u64 {
    let mut handle = 0;
    assert_eq!(unsafe { couch_host_acquire(ABI_VERSION, &mut handle) }, OK);
    handle
}

fn poll(handle: u64) -> Option<Value> {
    let (mut text, mut length) = (std::ptr::null_mut(), 0);
    assert_eq!(
        unsafe { couch_host_poll(handle, &mut text, &mut length) },
        OK
    );
    if text.is_null() {
        return None;
    }
    let value =
        serde_json::from_slice(unsafe { std::slice::from_raw_parts(text, length) }).unwrap();
    unsafe { couch_host_free(text, length) };
    Some(value)
}

fn change(handle: u64, name: &'static str) {
    assert!(board().holders.contains_key(&handle));
    board().changed(name);
}

/// A wait of `handle` on its own thread, returned once it is asleep. It gives the status and
/// whether it ended long before its time.
fn sleeping_wait(handle: u64) -> JoinHandle<(i32, bool)> {
    let wait = thread::spawn(move || {
        let start = Instant::now();
        let status = couch_host_wait(handle, 60_000);
        (status, start.elapsed() < Duration::from_secs(30))
    });
    loop {
        // The flag is set under the lock that the wait gives up only by sleeping.
        if board().holders[&handle].waiting {
            return wait;
        }
        thread::yield_now();
    }
}

#[test]
fn a_panic_becomes_a_status() {
    assert_eq!(guard(|| panic!("boom")), E_INTERNAL);
}

#[test]
fn every_holder_sees_a_change_made_once() {
    let _turn = turn();
    let (first, second) = (acquire(), acquire());
    change(first, "trouble");
    change(first, "trouble");
    change(second, "firewall");
    let changed = json!({"changed": ["firewall", "trouble"]});
    assert_eq!(poll(first), Some(changed.clone()));
    assert_eq!(poll(first), None);
    assert_eq!(poll(second), Some(changed));
    assert_eq!(poll(second), None);
    let late = acquire();
    assert_eq!(poll(late), None, "nothing changed since it was acquired");
    for handle in [first, second, late] {
        assert_eq!(couch_host_release(handle), OK);
    }
}

#[test]
fn a_change_wakes_a_wait_and_stays_until_it_is_polled() {
    let _turn = turn();
    let handle = acquire();
    let wait = sleeping_wait(handle);
    change(handle, "trouble");
    assert_eq!(wait.join().unwrap(), (OK, true));
    assert_eq!(couch_host_wait(handle, 60_000), OK);
    assert_eq!(poll(handle), Some(json!({"changed": ["trouble"]})));
    assert_eq!(couch_host_release(handle), OK);
}

#[test]
fn a_stop_wakes_every_holders_wait() {
    let _turn = turn();
    let (first, second) = (acquire(), acquire());
    assert_eq!(couch_host_start(first), OK);
    let waits = [sleeping_wait(first), sleeping_wait(second)];
    assert_eq!(couch_host_stop(second), OK);
    for wait in waits {
        assert_eq!(wait.join().unwrap(), (OK, true));
    }
    assert_eq!(couch_host_release(first), OK);
    assert_eq!(couch_host_release(second), OK);
}

#[test]
fn a_release_wakes_the_released_holders_wait_only() {
    let _turn = turn();
    let (first, second) = (acquire(), acquire());
    let released = sleeping_wait(first);
    let kept = sleeping_wait(second);
    assert_eq!(couch_host_release(first), OK);
    assert_eq!(released.join().unwrap(), (E_HANDLE, true));
    assert!(!kept.is_finished());
    // The last release, while a wait sleeps.
    assert_eq!(couch_host_release(second), OK);
    assert_eq!(kept.join().unwrap(), (E_HANDLE, true));
}

#[test]
fn configure_replaces_the_facts_before_and_after_start() {
    let _turn = turn();
    let handle = acquire();
    let executable = std::env::current_exe().unwrap();
    let directory = std::env::temp_dir();
    let facts = |name: &str, url: Option<&str>| {
        let mut facts = json!({"name": name, "host": "192.168.1.5", "port": 13337,
            "executable": executable, "settings_dir": directory, "firewall": true});
        if let Some(url) = url {
            facts["url"] = json!(url);
        }
        json!({ "configure": facts }).to_string()
    };
    let configure = |request: String| answer(handle, &request);
    let stored = || {
        let mut stored = None;
        with_host(handle, |host| {
            stored = host
                .facts
                .as_ref()
                .map(|facts| (facts.name.clone(), facts.url.clone()));
            OK
        });
        stored
    };
    assert_eq!(stored(), None);
    let url = "http://192.168.1.5:13337/";
    assert_eq!(configure(facts("Living room", Some(url))), Ok("{}".into()));
    assert_eq!(stored(), Some(("Living room".into(), Some(url.into()))));
    assert_eq!(couch_host_start(handle), OK);
    assert_eq!(configure(facts("Den", None)), Ok("{}".into()));
    assert_eq!(stored(), Some(("Den".into(), None)));
    // A refused request with the name twice leaves the earlier facts in place.
    let repeated = format!(r#"{{"configure":{{}},{}"#, &facts("Attic", None)[1..]);
    assert_eq!(configure(repeated), Err(E_REQUEST));
    assert_eq!(stored(), Some(("Den".into(), None)));
    with_host(handle, |host| {
        let facts = host.facts.as_ref().unwrap();
        assert_eq!(facts.host, "192.168.1.5");
        assert_eq!(facts.port, 13337);
        assert_eq!(facts.executable, Path::new(&executable));
        assert_eq!(facts.settings_dir, Path::new(&directory));
        assert!(facts.firewall);
        OK
    });
    assert_eq!(couch_host_release(handle), OK);
}

/// A firewall rule is called after the game, and after the host where the mod names no game.
#[test]
fn a_firewall_rule_takes_the_title_of_the_game() {
    let _turn = turn();
    let handle = acquire();
    let configure = |title: Option<Value>| {
        let mut facts = json!({"name": "Living room", "host": "192.168.1.5", "port": 13337,
            "executable": std::env::current_exe().unwrap(),
            "settings_dir": std::env::temp_dir(), "firewall": true});
        if let Some(title) = title {
            facts["title"] = title;
        }
        answer(handle, &json!({ "configure": facts }).to_string())
    };
    let title = || {
        let mut title = None;
        with_host(handle, |host| {
            title = host.target().map(|target| target.title().to_owned());
            OK
        });
        title.unwrap()
    };
    for (given, expected) in [
        (Some(json!("A Game")), "A Game"),
        (None, "Living room"),
        (Some(Value::Null), "Living room"),
        (Some(json!(" \0")), "Living room"),
    ] {
        assert_eq!(configure(given), Ok("{}".into()));
        assert_eq!(title(), expected);
    }
    assert_eq!(configure(Some(json!("A Game"))), Ok("{}".into()));
    assert_eq!(configure(Some(json!(7))), Err(E_REQUEST));
    assert_eq!(title(), "A Game");
    with_host(handle, |host| {
        assert_eq!(host.facts.as_ref().unwrap().name, "Living room");
        OK
    });
    assert_eq!(couch_host_release(handle), OK);
}

/// What the mod does, over the host's own thread, with a fake network.
#[test]
fn a_started_host_announces_and_says_who_could_not_get_in() {
    let _turn = turn();
    let (first, second) = (acquire(), acquire());
    let net = FakeNet::default();
    net.wire().adapters = vec![adapter("eth0", "192.168.1.5")];
    with_host(first, |host| {
        host.net = Arc::new(net.clone());
        OK
    });
    let call = |handle, request: Value| -> Result<Value, i32> {
        answer(handle, &request.to_string()).map(|text| serde_json::from_str(&text).unwrap())
    };
    let state = |handle| call(handle, json!({"state": {}})).unwrap();
    let firewall = json!({"verdict": "unknown", "system": "", "command": "", "blocking": [], "allowed": [], "networks": [],
            "busy": "", "result": ""});
    let idle = json!({"id": "", "announcing": false, "trouble": [], "firewall": firewall});
    assert_eq!(state(first), idle);
    let announce = |on: bool| call(first, json!({ "announce": on }));
    assert_eq!(announce(true), Err(E_REQUEST), "not started");
    assert_eq!(announce(false), Ok(json!({})));
    assert_eq!((poll(first), poll(second)), (None, None));

    assert_eq!(couch_host_start(first), OK);
    assert_eq!(announce(true), Ok(json!({})));
    let announcing = Some(json!({"changed": ["announcing"]}));
    assert_eq!(
        (poll(first), poll(second)),
        (announcing.clone(), announcing)
    );
    assert_eq!(net.wire().opened, 0, "nothing to say before `configure`");

    // A folder of this run's own, beside the test program under the build's folder.
    let settings = std::env::current_exe()
        .unwrap()
        .with_file_name(format!("host-settings-{}", std::process::id()));
    let configure = |name: &str| {
        let facts = json!({"name": name, "host": "192.168.1.5", "port": 13337, "firewall": false,
            "executable": std::env::current_exe().unwrap(), "settings_dir": &settings});
        assert_eq!(call(first, json!({ "configure": facts })), Ok(json!({})));
    };
    configure("Living room");
    let id = state(second)["id"].as_str().unwrap().to_owned();
    assert_eq!(id.len(), 32);
    // The announcement that the thread sends once it has been woken.
    let announced = |name: &str| loop {
        if net
            .wire()
            .sent
            .iter()
            .any(|(_, _, text)| text.contains(name))
        {
            break;
        }
        thread::yield_now();
    };
    announced("Living room");
    // A later `configure` is what is announced from then on.
    configure("Den");
    announced("Den");

    for (source, code) in [("192.168.1.9", "timeout"), ("192.168.1.10", "refused")] {
        let trouble = json!({"t": "couchcoop-trouble", "v": 1, "id": id, "port": 13337,
            "code": code});
        net.put("192.168.1.5", source, trouble.to_string());
    }
    let rows = || state(second)["trouble"].as_array().unwrap().len();
    while rows() < 2 {
        assert_eq!(couch_host_wait(first, 60_000), OK);
        assert_eq!(poll(first), Some(json!({"changed": ["trouble"]})));
    }
    // The second holder has not polled since the rows appeared.
    let connected = json!({"connected": {"address": "::ffff:192.168.1.9"}});
    assert_eq!(call(first, connected), Ok(json!({})));
    assert_eq!(poll(second), Some(json!({"changed": ["trouble"]})));
    let left = state(second)["trouble"].clone();
    assert_eq!(left.as_array().unwrap().len(), 1);
    assert_eq!(left[0]["address"], "192.168.1.10");
    assert_eq!(left[0]["code"], "refused");
    assert!(left[0]["age_s"].as_u64().unwrap() < 60);
    assert_eq!(poll(first), Some(json!({"changed": ["trouble"]})));

    // Also when the device gets in before any holder has polled its row.
    let trouble = json!({"t": "couchcoop-trouble", "v": 1, "id": id, "port": 13337,
        "code": "timeout"});
    net.put("192.168.1.5", "192.168.1.11", trouble.to_string());
    while rows() < 2 {
        assert_eq!(couch_host_wait(first, 60_000), OK);
    }
    let connected = json!({"connected": {"address": "192.168.1.11"}});
    assert_eq!(call(second, connected), Ok(json!({})));
    for holder in [first, second] {
        assert_eq!(poll(holder), Some(json!({"changed": ["trouble"]})));
    }
    assert_eq!(state(first)["trouble"].as_array().unwrap().len(), 1);
    assert_eq!(state(first)["trouble"][0]["address"], "192.168.1.10");

    assert_eq!(net.wire().open.len(), 1);
    assert_eq!(announce(false), Ok(json!({})));
    assert!(net.wire().open.is_empty(), "closed before the answer");
    assert_eq!(state(first)["announcing"], false);
    assert_eq!(state(first)["trouble"].as_array().unwrap().len(), 1);
    assert_eq!(poll(first), Some(json!({"changed": ["announcing"]})));

    // A stop ends the announcing too.
    assert_eq!(announce(true), Ok(json!({})));
    announced("Den");
    while net.wire().open.is_empty() {
        thread::yield_now();
    }
    assert_eq!(couch_host_stop(second), OK);
    assert!(net.wire().open.is_empty());
    assert_eq!(state(first)["announcing"], false);

    // The last release too, and the next host knows nothing of the rows.
    assert_eq!(couch_host_start(first), OK);
    assert_eq!(announce(true), Ok(json!({})));
    while net.wire().open.is_empty() {
        thread::yield_now();
    }
    assert_eq!(couch_host_release(first), OK);
    assert_eq!(net.wire().open.len(), 1, "another holder is left");
    assert_eq!(couch_host_release(second), OK);
    assert!(net.wire().open.is_empty());
    let next = acquire();
    assert_eq!(state(next), idle);
    assert_eq!(couch_host_release(next), OK);
    std::fs::remove_dir_all(settings).unwrap();
}

/// One request through the C interface.
fn c_call(handle: u64, request: &Value) -> Result<Value, i32> {
    let request = request.to_string();
    let (mut text, mut length) = (std::ptr::null_mut(), 0);
    let status = unsafe {
        couch_host_call(
            handle,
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

#[test]
fn a_reply_keeps_the_limits_that_a_client_reads() {
    let _turn = turn();
    let handle = acquire();
    let settings = std::env::current_exe()
        .unwrap()
        .with_file_name(format!("host-limits-{}", std::process::id()));
    let configure = |name: &str, host: &str, url: &str| {
        let facts = json!({"name": name, "host": host, "url": url, "port": 13337,
            "executable": std::env::current_exe().unwrap(), "settings_dir": &settings,
            "firewall": false});
        c_call(handle, &json!({ "configure": facts }))
    };
    let reply = || {
        let probe = r#"{"t":"couchcoop-discover","v":1}"#;
        let answer = c_call(handle, &json!({"discovery": {"datagram": probe}})).unwrap();
        answer["reply"].as_str().unwrap().to_owned()
    };
    // What a client reads in it, which is something.
    let read = || {
        let reply = reply();
        assert!(reply.len() <= 16 * 1024, "{} bytes", reply.len());
        let read = read_reply(&reply);
        assert!(!read.is_null(), "{reply}");
        read
    };
    // Characters of four bytes and two UTF-16 units each.
    let wide = |count: usize| "\u{1f3ae}".repeat(count);
    let (address, url) = ("192.168.1.5", "http://192.168.1.5:13337/");

    // A long name, or one with NUL, is what the player chose: the reply carries what it can.
    for (name, kept) in [
        (wide(512), wide(512)),
        (wide(513), wide(512)),
        (wide(15_000), wide(512)),
        ("Living\0 room".into(), "Living room".into()),
        (format!("\0{}", wide(512)), wide(512)),
    ] {
        assert_eq!(configure(&name, address, url), Ok(json!({})));
        assert_eq!(read()["name"], kept.as_str());
    }

    let host = "h".repeat(253);
    assert_eq!(configure("Den", &host, url), Ok(json!({})));
    assert_eq!(read()["host"], host.as_str());
    let longest = "u".repeat(512);
    assert_eq!(configure("Den", address, &longest), Ok(json!({})));
    assert_eq!(read()["url"], longest.as_str());

    let before = reply();
    for (label, host, url) in [
        ("a host of 254", "h".repeat(254), url.to_owned()),
        ("a host with NUL", "h\0".into(), url.to_owned()),
        ("a url of 513", address.to_owned(), "u".repeat(513)),
        ("a url with NUL", address.to_owned(), "u\0".into()),
    ] {
        assert_eq!(configure("Attic", &host, &url), Err(E_REQUEST), "{label}");
        assert_eq!(reply(), before, "{label}: the earlier facts stay");
    }

    // The largest legal reply.
    assert_eq!(configure(&wide(512), &wide(253), &wide(512)), Ok(json!({})));
    assert_eq!(read()["id"].as_str().map(str::len), Some(32));
    assert_eq!(couch_host_release(handle), OK);
    std::fs::remove_dir_all(settings).unwrap();
}

#[test]
fn a_row_that_expires_after_a_stop_is_reported_to_every_holder() {
    let _turn = turn();
    let (first, second) = (acquire(), acquire());
    assert_eq!(couch_host_start(first), OK);
    board().announcer.hear("192.168.1.9");
    assert_eq!(couch_host_stop(first), OK);
    for holder in [first, second] {
        // The stop itself ends one wait.
        assert_eq!(couch_host_wait(holder, 0), OK);
        assert_eq!(poll(holder), None);
    }
    let told_once = || {
        for holder in [first, second] {
            assert_eq!(poll(holder), Some(json!({"changed": ["trouble"]})));
            assert_eq!(poll(holder), None);
        }
    };

    // The row has 300 ms left of its 2 minutes.
    board().announcer.age(Duration::from_millis(119_700));
    let start = Instant::now();
    assert_eq!(couch_host_wait(first, 10_000), OK);
    assert!(start.elapsed() < Duration::from_secs(5));
    told_once();

    // Without a wait, the next poll says it.
    board().announcer.hear("192.168.1.10");
    board().announcer.age(Duration::from_secs(120));
    told_once();
    for holder in [first, second] {
        assert_eq!(couch_host_release(holder), OK);
    }
}
