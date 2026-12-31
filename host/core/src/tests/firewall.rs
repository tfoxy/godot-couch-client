//! The firewall's requests, with a stand-in for Windows that the test holds and lets go.

use std::net::Ipv4Addr;
use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};

use serde_json::json;

use super::*;
use crate::address::{self, Adapter};
use crate::firewall::Prompt;

#[derive(Default)]
struct World {
    /// The prompt is not answered yet.
    hold_prompt: bool,
    /// A reading does not end by itself.
    hold_reading: bool,
    refuse: bool,
    not_shown: bool,
    no_pin: bool,
    /// The elevated process of an earlier change still runs.
    changing: bool,
    /// What a reading reports.
    facts: Option<String>,
    /// What was asked of the system, in order.
    asked: Vec<&'static str>,
    adapters: Option<Vec<Adapter>>,
    network_hosts: Vec<String>,
    scripts: Vec<String>,
}

#[derive(Default)]
struct Windows {
    world: Mutex<World>,
    moved: Condvar,
}

impl Windows {
    fn with(facts: &str) -> Arc<Self> {
        let windows = Self::default();
        {
            let mut world = windows.world();
            world.facts = self::facts(facts);
            world.adapters = Some(vec![adapter("192.168.1.5", 7), adapter("192.168.2.5", 19)]);
        }
        Arc::new(windows)
    }

    fn world(&self) -> MutexGuard<'_, World> {
        self.world.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn let_go(&self) {
        let mut world = self.world();
        world.hold_prompt = false;
        world.hold_reading = false;
        self.moved.notify_all();
    }

    fn asked(&self) -> Vec<&'static str> {
        self.world().asked.clone()
    }

    fn until_asked(&self, what: &str) {
        let deadline = Instant::now() + Duration::from_secs(30);
        while !self.world().asked.contains(&what) {
            assert!(Instant::now() < deadline, "never asked to {what}");
            thread::yield_now();
        }
    }
}

fn adapter(address: &str, index: u32) -> Adapter {
    let mut adapter = Adapter::parse(&json!({"name": address, "type": "Ethernet", "up": true,
        "loopback": false, "address": address, "origin": "Dhcp", "gateway": true,
        "virtual": ""}))
    .unwrap();
    adapter.index = NonZeroU32::new(index);
    adapter
}

impl System for Windows {
    fn network(&self, host: &str) -> Option<(Ipv4Addr, NonZeroU32)> {
        assert_eq!(thread::current().name(), Some("couch-host-firewall"));
        let mut world = self.world();
        world.network_hosts.push(host.to_owned());
        address::players_network(world.adapters.as_ref()?, host)
    }

    fn query(&self, script: &str, _: Duration, cancel: &AtomicBool) -> Option<String> {
        let mut world = self.world();
        world.scripts.push(script.to_owned());
        world.asked.push("read");
        while world.hold_reading && !cancel.load(Ordering::SeqCst) {
            // Nothing notifies of a cancel.
            world = self
                .moved
                .wait_timeout(world, Duration::from_millis(5))
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        let facts = world.facts.clone();
        world.asked.push("read ended");
        facts.filter(|_| !cancel.load(Ordering::SeqCst))
    }

    fn elevate(&self, script: &str, _: Duration) -> Prompt {
        let mut world = self.world();
        world.scripts.push(script.to_owned());
        world.asked.push("prompt");
        while world.hold_prompt {
            world = self
                .moved
                .wait(world)
                .unwrap_or_else(PoisonError::into_inner);
        }
        match (world.refuse, world.not_shown) {
            (true, _) => Prompt::Refused,
            (_, true) => Prompt::NotShown,
            _ => Prompt::Answered,
        }
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        Some(Vec::new())
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        Some(Vec::new())
    }

    fn changing(&self) -> bool {
        self.world().changing
    }

    fn pin(&self) -> bool {
        let mut world = self.world();
        world.asked.push("pin");
        !world.no_pin
    }
}

fn executable() -> String {
    std::env::current_exe()
        .unwrap()
        .to_str()
        .unwrap()
        .to_owned()
}

/// What a reading reports that comes to `verdict`, and nothing for `unknown`.
fn facts(verdict: &str) -> Option<String> {
    let rule = |name: &str, action: &str, protocol: &str| {
        json!({"name": name, "displayName": "Game rule", "program": executable(), "direction": "Inbound", "enabled": "True",
            "action": action, "profiles": "Any", "source": "Local", "protocol": protocol,
            "localPorts": ["Any"], "remoteAddresses": ["Any"], "limits": []})
    };
    let rules = match verdict {
        "allowed" => vec![rule("tcp", "Allow", "TCP"), rule("udp", "Allow", "UDP")],
        "blocked" => vec![rule("block", "Block", "Any")],
        "not_allowed" | "managed" => Vec::new(),
        _ => return None,
    };
    let inbound = if verdict == "managed" {
        "False"
    } else {
        "NotConfigured"
    };
    let profile = json!({"name": "Private", "enabled": "True", "allowInbound": inbound,
        "allowLocalRules": "NotConfigured"});
    let facts = json!({"filters": 1, "networks": ["Private"], "profiles": [profile],
        "rules": rules});
    Some(facts.to_string())
}

fn call(handle: u64, request: Value) -> Result<Value, i32> {
    answer(handle, &request.to_string()).map(|text| serde_json::from_str(&text).unwrap())
}

/// A folder of this run's own for the host's settings, beside the test program.
fn settings() -> PathBuf {
    std::env::current_exe()
        .unwrap()
        .with_file_name(format!("firewall-settings-{}", std::process::id()))
}

fn configure(handle: u64, port: u16, name: &str, firewall: bool) {
    configure_at(handle, "192.168.1.5", port, name, firewall);
}

fn configure_at(handle: u64, host: &str, port: u16, name: &str, firewall: bool) {
    let facts = json!({"name": name, "host": host, "port": port,
        "executable": executable(), "settings_dir": settings(), "firewall": firewall});
    assert_eq!(call(handle, json!({ "configure": facts })), Ok(json!({})));
}

fn install(handle: u64, system: Arc<dyn System>) {
    assert_eq!(use_firewall_system(handle, system), OK);
}

/// A started and configured host with `windows`.
fn host(windows: &Arc<Windows>) -> u64 {
    let handle = acquire();
    install(handle, Arc::clone(windows) as Arc<dyn System>);
    configure(handle, 13337, "Game", true);
    assert_eq!(couch_host_start(handle), OK);
    handle
}

fn ask(handle: u64, what: &str) {
    assert_eq!(call(handle, json!({ "firewall": what })), Ok(json!({})));
}

fn state(handle: u64) -> Value {
    call(handle, json!({"state": {}})).unwrap()["firewall"].take()
}

fn is(verdict: &str, busy: &str, result: &str) -> Value {
    let mut state = json!({"verdict": verdict, "busy": busy, "result": result,
        "system": "", "command": "", "blocking": [], "allowed": [], "networks": []});
    if verdict != "unknown" {
        state["system"] = json!("windows");
        state["networks"] = json!(["private"]);
    }
    match verdict {
        "blocked" => state["blocking"] = json!(["Game rule"]),
        "allowed" => state["allowed"] = json!(["domain", "private", "public"]),
        _ => {}
    }
    state
}

/// The state once nothing runs.
fn settled(handle: u64) -> Value {
    let deadline = Instant::now() + Duration::from_secs(30);
    loop {
        let state = state(handle);
        if state["busy"] == "" {
            return state;
        }
        assert!(Instant::now() < deadline, "still busy: {state}");
        thread::yield_now();
    }
}

/// Releases, and removes what the host wrote; a later `state` makes it again.
fn release(handle: u64) {
    assert_eq!(couch_host_release(handle), OK);
    let _ = std::fs::remove_dir_all(settings());
}

#[test]
fn a_reading_shows_its_verdict_to_every_holder() {
    let _turn = turn();
    for verdict in ["allowed", "blocked", "not_allowed", "managed", "unknown"] {
        let windows = Windows::with(verdict);
        let handle = host(&windows);
        let other = acquire();
        ask(handle, "read");
        assert_eq!(settled(handle), is(verdict, "", ""));
        let changed = Some(json!({"changed": ["firewall"]}));
        assert_eq!((poll(handle), poll(other)), (changed.clone(), changed));
        assert_eq!(windows.asked(), ["read", "read ended"]);
        release(other);
        release(handle);
    }
}

#[test]
fn a_different_display_name_alone_changes_the_firewall_state() {
    let _turn = turn();
    let windows = Windows::with("blocked");
    let handle = host(&windows);
    ask(handle, "read");
    let mut expected = is("blocked", "", "");
    assert_eq!(settled(handle), expected);
    let changed = Some(json!({"changed": ["firewall"]}));
    assert_eq!(poll(handle), changed);

    {
        let mut world = windows.world();
        world.facts = world
            .facts
            .take()
            .map(|s| s.replace("Game rule", "New name"));
        world.hold_reading = true;
    }
    ask(handle, "read");
    assert_eq!(state(handle), is("blocked", "read", ""));
    assert_eq!(poll(handle), changed);
    let wait = sleeping_wait(handle);
    windows.let_go();
    assert_eq!(wait.join().unwrap(), (OK, true));
    assert_eq!(poll(handle), changed);
    expected["blocking"] = json!(["New name"]);
    assert_eq!(state(handle), expected);
    assert_eq!(poll(handle), None);

    windows.world().facts = None;
    ask(handle, "read");
    assert_eq!(settled(handle), is("unknown", "", ""));
    release(handle);
}

#[test]
fn a_reading_and_a_change_use_the_players_network_index() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    configure_at(handle, "192.168.2.5", 13337, "Game", true);
    ask(handle, "read");
    assert_eq!(settled(handle), is("allowed", "", ""));
    windows.world().hold_prompt = true;
    ask(handle, "fix");
    windows.until_asked("prompt");
    // The adapter changes while the prompt is up. Its closing reading must use the same index.
    windows.world().adapters = Some(vec![adapter("192.168.2.5", 29)]);
    windows.let_go();
    assert_eq!(settled(handle), is("allowed", "", "done"));
    {
        let world = windows.world();
        assert_eq!(world.network_hosts, ["192.168.2.5", "192.168.2.5"]);
        assert_eq!(world.scripts.len(), 3);
        for script in &world.scripts {
            assert!(script.contains("\n$index = 19\n"));
            assert!(script.contains(
                "Get-NetConnectionProfile | Where-Object { $_.InterfaceIndex -eq $index }"
            ));
        }
    }
    ask(handle, "read");
    assert_eq!(settled(handle), is("allowed", "", ""));
    assert!(windows.world().scripts[3].contains("\n$index = 29\n"));
    release(handle);
}

#[test]
fn no_address_starts_no_reading_or_prompt() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    for (adapters, work, result) in [
        (None, "read", ""),
        (None, "fix", "unknown"),
        (Some(Vec::new()), "read", ""),
        (Some(Vec::new()), "fix", "unknown"),
    ] {
        // Even a previously allowed reading is forgotten when no address can be found.
        windows.world().adapters = Some(vec![adapter("192.168.1.5", 7)]);
        ask(handle, "read");
        assert_eq!(settled(handle), is("allowed", "", ""));
        {
            let mut world = windows.world();
            world.adapters = adapters;
            world.asked.clear();
            world.scripts.clear();
        }
        ask(handle, work);
        assert_eq!(settled(handle), is("unknown", "", result));
        let expected = if work == "fix" {
            vec!["pin"]
        } else {
            Vec::new()
        };
        assert_eq!(windows.asked(), expected);
        assert!(windows.world().scripts.is_empty());
    }
    release(handle);
}

#[test]
fn a_change_shows_each_result() {
    let _turn = turn();
    for (verdict, result) in [
        ("allowed", "done"),
        ("blocked", "not_fixed"),
        ("not_allowed", "not_fixed"),
        ("managed", "managed"),
        ("unknown", "unknown"),
    ] {
        let windows = Windows::with(verdict);
        let handle = host(&windows);
        ask(handle, "fix");
        assert_eq!(settled(handle), is(verdict, "", result));
        assert_eq!(poll(handle), Some(json!({"changed": ["firewall"]})));
        // The library is pinned before the thread that shows the prompt.
        assert_eq!(windows.asked(), ["pin", "prompt", "read", "read ended"]);
        release(handle);
    }
}

#[test]
fn a_refused_prompt_needs_no_reading_and_keeps_the_verdict() {
    let _turn = turn();
    let windows = Windows::with("not_allowed");
    let handle = host(&windows);
    ask(handle, "read");
    settled(handle);
    windows.world().refuse = true;
    ask(handle, "fix");
    assert_eq!(settled(handle), is("not_allowed", "", "refused"));
    assert_eq!(windows.asked(), ["read", "read ended", "pin", "prompt"]);
    // The next request starts with no result.
    windows.world().hold_reading = true;
    ask(handle, "read");
    assert_eq!(state(handle), is("not_allowed", "read", ""));
    windows.let_go();
    settled(handle);
    release(handle);
}

#[test]
fn no_prompt_is_shown_when_the_library_cannot_be_pinned() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    windows.world().no_pin = true;
    let handle = host(&windows);
    ask(handle, "fix");
    assert_eq!(state(handle), is("unknown", "", "unknown"));
    assert_eq!(windows.asked(), ["pin"]);
    release(handle);
}

#[test]
fn a_second_request_while_one_runs_does_nothing() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    windows.world().hold_reading = true;
    ask(handle, "read");
    windows.until_asked("read");
    ask(handle, "read");
    ask(handle, "fix");
    assert_eq!(state(handle), is("unknown", "read", ""));
    windows.let_go();
    assert_eq!(settled(handle), is("allowed", "", ""));
    assert_eq!(windows.asked(), ["read", "read ended"]);

    windows.world().hold_prompt = true;
    ask(handle, "fix");
    windows.until_asked("prompt");
    ask(handle, "fix");
    ask(handle, "read");
    assert_eq!(state(handle), is("allowed", "fix", ""));
    windows.let_go();
    assert_eq!(settled(handle), is("allowed", "", "done"));
    let prompts = windows.asked().iter().filter(|&&a| a == "prompt").count();
    assert_eq!(prompts, 1);
    release(handle);
}

#[test]
fn no_change_is_asked_while_the_process_of_an_earlier_one_runs() {
    let _turn = turn();
    let windows = Windows::with("not_allowed");
    let handle = host(&windows);
    ask(handle, "fix");
    settled(handle);
    poll(handle);
    windows.world().changing = true;
    ask(handle, "fix");
    assert_eq!(state(handle), is("not_allowed", "", "not_fixed"));
    assert_eq!(poll(handle), None);
    // A reading changes nothing, and so may run.
    ask(handle, "read");
    assert_eq!(settled(handle), is("not_allowed", "", ""));
    windows.world().changing = false;
    ask(handle, "fix");
    settled(handle);
    let prompts = windows.asked().iter().filter(|&&a| a == "prompt").count();
    assert_eq!(prompts, 2);
    release(handle);
}

#[test]
fn a_prompt_that_cannot_be_shown_gives_unknown_without_a_reading() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    windows.world().not_shown = true;
    let handle = host(&windows);
    ask(handle, "fix");
    assert_eq!(settled(handle), is("unknown", "", "unknown"));
    assert_eq!(windows.asked(), ["pin", "prompt"]);
    release(handle);
}

#[test]
fn a_stop_waits_for_nothing_and_what_runs_still_finishes() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    windows.world().hold_reading = true;
    ask(handle, "read");
    windows.until_asked("read");
    assert_eq!(couch_host_stop(handle), OK);
    assert_eq!(state(handle), is("unknown", "read", ""));
    windows.let_go();
    assert_eq!(settled(handle), is("allowed", "", ""));
    let refused = call(handle, json!({"firewall": "read"}));
    assert_eq!(refused, Err(E_REQUEST), "stopped");

    assert_eq!(couch_host_start(handle), OK);
    windows.world().hold_prompt = true;
    ask(handle, "fix");
    windows.until_asked("prompt");
    assert_eq!(couch_host_stop(handle), OK);
    assert_eq!(state(handle), is("allowed", "fix", ""));
    windows.let_go();
    assert_eq!(settled(handle), is("allowed", "", "done"));
    release(handle);
}

#[test]
fn the_last_release_ends_a_reading_and_joins_its_thread() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    let other = acquire();
    windows.world().hold_reading = true;
    ask(handle, "read");
    windows.until_asked("read");
    release(other);
    assert_eq!(state(handle), is("unknown", "read", ""), "not the last");
    // Only a cancel ends this reading.
    release(handle);
    assert_eq!(windows.asked(), ["read", "read ended"]);
    assert_eq!(Arc::strong_count(&windows), 1, "the thread has ended");

    let next = acquire();
    assert_eq!(state(next), is("unknown", "", ""));
    release(next);
}

#[test]
fn a_change_outlives_the_last_release_and_no_later_host_sees_its_result() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    windows.world().hold_prompt = true;
    ask(handle, "fix");
    windows.until_asked("prompt");
    // It returns while the prompt is still there.
    release(handle);

    let later = Windows::with("allowed");
    let next = host(&later);
    assert_eq!(state(next), is("unknown", "fix", ""));
    ask(next, "fix");
    ask(next, "read");
    assert!(later.asked().is_empty(), "refused as busy");
    poll(next);

    windows.let_go();
    assert_eq!(settled(next), is("unknown", "", ""));
    assert_eq!(windows.asked(), ["pin", "prompt", "read", "read ended"]);
    assert_eq!(poll(next), Some(json!({"changed": ["firewall"]})));
    ask(next, "fix");
    assert_eq!(settled(next), is("allowed", "", "done"));
    release(next);
}

#[test]
fn nothing_is_asked_before_start_or_configure_or_against_the_mods_wish() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = acquire();
    install(handle, Arc::clone(&windows) as Arc<dyn System>);
    let request = |what: &str| call(handle, json!({ "firewall": what }));
    assert_eq!(request("read"), Err(E_REQUEST), "not started");
    assert_eq!(couch_host_start(handle), OK);
    for what in ["read", "fix"] {
        assert_eq!(request(what), Ok(json!({})), "not configured");
    }
    configure(handle, 13337, "Game", false);
    for what in ["read", "fix"] {
        assert_eq!(request(what), Ok(json!({})), "firewall: false");
    }
    assert_eq!(request("off"), Err(E_REQUEST));
    assert_eq!(call(handle, json!({"firewall": true})), Err(E_REQUEST));
    assert_eq!(state(handle), is("unknown", "", ""));
    assert_eq!(poll(handle), None);
    assert!(windows.asked().is_empty());
    release(handle);
}

#[test]
fn a_reading_is_forgotten_with_its_program_port_and_host() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    ask(handle, "fix");
    settled(handle);
    poll(handle);
    configure(handle, 13337, "Another name", true);
    assert_eq!(state(handle), is("allowed", "", "done"));
    assert_eq!(poll(handle), None);
    configure(handle, 13338, "Game", true);
    assert_eq!(state(handle), is("unknown", "", ""));
    assert_eq!(poll(handle), Some(json!({"changed": ["firewall"]})));

    // A host-only change also forgets the complete report and result.
    ask(handle, "fix");
    assert_eq!(settled(handle), is("allowed", "", "done"));
    poll(handle);
    configure_at(handle, "192.168.2.5", 13338, "Game", true);
    assert_eq!(state(handle), is("unknown", "", ""));
    assert_eq!(poll(handle), Some(json!({"changed": ["firewall"]})));
    assert!(windows
        .world()
        .network_hosts
        .iter()
        .all(|host| host == "192.168.1.5"));

    // A change that runs across a host-only change must also forget its result.
    windows.world().hold_prompt = true;
    windows.world().asked.clear();
    ask(handle, "fix");
    windows.until_asked("prompt");
    configure_at(handle, "192.168.1.5", 13338, "Game", true);
    windows.let_go();
    assert_eq!(settled(handle), is("unknown", "", ""));

    // A reading that runs across such a change says nothing.
    windows.world().hold_reading = true;
    windows.world().asked.clear();
    ask(handle, "read");
    windows.until_asked("read");
    configure_at(handle, "192.168.2.5", 13338, "Game", true);
    windows.let_go();
    assert_eq!(settled(handle), is("unknown", "", ""));

    windows.world().hold_reading = true;
    windows.world().asked.clear();
    ask(handle, "read");
    windows.until_asked("read");
    configure(handle, 13337, "Game", false);
    windows.let_go();
    assert_eq!(settled(handle), is("unknown", "", ""));
    release(handle);
}

#[cfg(not(any(windows, target_os = "linux")))]
#[test]
fn a_system_without_the_firewall_starts_nothing() {
    let _turn = turn();
    assert!(!crate::firewall::Native.supported());
    // The host keeps its own system, which is that one.
    let handle = acquire();
    configure(handle, 13337, "Game", true);
    assert_eq!(couch_host_start(handle), OK);
    for what in ["read", "fix"] {
        ask(handle, what);
        assert_eq!(state(handle), is("unknown", "", ""));
    }
    assert_eq!(poll(handle), None);
    with_host(handle, |host| {
        assert!(host.reading.is_none());
        OK
    });
    release(handle);
}

/// A clock that only a wait moves. The prompt's change and the reading both go on for an hour, and
/// each is left after what it was given.
#[derive(Default)]
struct Slow(Mutex<Duration>);

impl Slow {
    fn wait(&self, limit: Duration) {
        let hour = Duration::from_secs(3600);
        *self.0.lock().unwrap() += hour.min(limit);
    }
}

impl System for Slow {
    fn network(&self, _: &str) -> Option<(Ipv4Addr, NonZeroU32)> {
        Some((Ipv4Addr::new(192, 168, 1, 5), NonZeroU32::new(7).unwrap()))
    }

    fn query(&self, _: &str, limit: Duration, _: &AtomicBool) -> Option<String> {
        self.wait(limit);
        None
    }

    fn elevate(&self, _: &str, wait: Duration) -> Prompt {
        self.wait(wait);
        Prompt::Answered
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        Some(Vec::new())
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        Some(Vec::new())
    }

    fn pin(&self) -> bool {
        true
    }
}

#[test]
fn a_change_and_a_reading_that_overrun_end_within_75_seconds() {
    let _turn = turn();
    let clock = Arc::new(Slow::default());
    let handle = acquire();
    install(handle, Arc::clone(&clock) as Arc<dyn System>);
    configure(handle, 13337, "Game", true);
    assert_eq!(couch_host_start(handle), OK);
    ask(handle, "fix");
    assert_eq!(settled(handle), is("unknown", "", "unknown"));
    let after = *clock.0.lock().unwrap();
    // 45 seconds for the change, then 30 for the reading.
    assert_eq!(after, Duration::from_secs(75));
    release(handle);
}

#[test]
fn udp_ports_are_bounded_and_a_change_forgets_the_reading() {
    let _turn = turn();
    let windows = Windows::with("allowed");
    let handle = host(&windows);
    let configure_ports = |ports: Value| {
        call(
            handle,
            json!({"configure":{
                "name":"Game","host":"192.168.1.5","port":13337,"executable":executable(),
                "settings_dir":settings(),"firewall":true,"udp_ports":ports
            }}),
        )
    };
    ask(handle, "read");
    assert_eq!(settled(handle)["verdict"], "allowed");
    for bad in [
        json!(null),
        json!(1),
        json!([0]),
        json!([-1]),
        json!([65536]),
        json!([1.2]),
        json!(["1"]),
        json!([true]),
        json!(vec![1; 129]),
    ] {
        assert_eq!(configure_ports(bad.clone()), Err(E_REQUEST), "{bad}");
        assert_eq!(state(handle)["verdict"], "allowed");
    }
    let ports = json!(vec![65535; 128]);
    assert_eq!(configure_ports(ports.clone()), Ok(json!({})));
    assert_eq!(state(handle), is("unknown", "", ""));
    ask(handle, "read");
    assert_eq!(settled(handle), is("allowed", "", ""));
    assert_eq!(configure_ports(ports), Ok(json!({})));
    assert_eq!(state(handle)["verdict"], "allowed");
    assert_eq!(configure_ports(json!([1, 65535])), Ok(json!({})));
    assert_eq!(state(handle)["verdict"], "unknown");
    assert_eq!(configure_ports(json!([])), Ok(json!({})));
    release(handle);
}
