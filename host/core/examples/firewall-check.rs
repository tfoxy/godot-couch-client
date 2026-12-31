//! The library's firewall reading and change, by hand. Not shipped.
//!   usage: firewall-check read|state|fix --program PATH --port N [--address IPv4]
//!          firewall-check serve --port N
//!          firewall-check self-test
//! `read`, `state` and `fix` ask about PATH and print JSON, with the selected address and index
//! on stderr; `fix` shows the system prompt. `serve` is a
//! game for them to be asked about: it listens on TCP and UDP N and announces itself through the
//! library. `self-test` runs the shipped script's rule choice in Windows PowerShell on the
//! recorded fixtures and changes nothing.

use std::io::{Read, Write};
use std::net::{Ipv4Addr, TcpListener, UdpSocket};
use std::num::{NonZeroU16, NonZeroU32};
use std::process::{exit, Command};
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use couch_host_core::firewall::{self, script, Native, Prompt, System, Target};
use couch_host_core::*;
use serde_json::{json, Value};

const USAGE: &str = "usage: firewall-check read|state|fix --program PATH --port N [--address IPv4]
       firewall-check serve --port N
       firewall-check self-test";

const FIXTURES: &str = include_str!("../src/firewall/fixtures.json");
const SELF_TEST: &str = include_str!("firewall-check.self-test.ps1");

fn stop(why: &str) -> ! {
    eprintln!("firewall-check: {why}\n{USAGE}");
    exit(2);
}

/// A port from 1 to 65535, and `None` for anything else.
fn port_of(text: &str) -> Option<NonZeroU16> {
    text.parse().ok()
}

/// The values of `--program`, `--port` and `--address`, as far as they are given.
fn options(arguments: &[String]) -> (Option<String>, Option<NonZeroU16>, Option<Ipv4Addr>) {
    let (mut program, mut port, mut address) = (None, None, None);
    for pair in arguments.chunks(2) {
        match pair {
            [name, value] if name == "--program" => program = Some(value.clone()),
            [name, value] if name == "--port" => match port_of(value) {
                Some(value) => port = Some(value),
                None => stop("a port is a number from 1 to 65535"),
            },
            [name, value] if name == "--address" => match value.parse() {
                Ok(value) => address = Some(value),
                Err(_) => stop("an address is IPv4"),
            },
            _ => stop("unknown or incomplete argument"),
        }
    }
    (program, port, address)
}

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let Some((command, rest)) = arguments.split_first() else {
        stop("no command");
    };
    let (program, port, address) = options(rest);
    // A non-offered address makes the library choose the first offered one.
    let host = address.unwrap_or(Ipv4Addr::LOCALHOST).to_string();
    match (command.as_str(), program, port, address) {
        ("read", Some(program), Some(port), _) => {
            let target = Target::new(&program, port, "firewall-check");
            let network = ReportingNative.network(&host);
            let verdict =
                firewall::read(&Native, &target, network, &AtomicBool::new(false)).verdict;
            println!(
                "{}",
                json!({"program": target.path(), "port": target.port(), "verdict": verdict.name()})
            );
        }
        ("state", Some(program), Some(port), _) => state(&program, port.get(), &host),
        ("fix", Some(program), Some(port), _) => {
            let target = Target::new(&program, port, "firewall-check");
            let network = ReportingNative.network(&host);
            let outcome = firewall::change(&Native, &target, network);
            let report = outcome.report.as_ref();
            let mut reply = json!({"program": target.path(), "port": target.port(), "result": outcome.result,
                "verdict": report.map(|r| r.verdict.name())});
            if outcome.result == "no_prompt" {
                reply["command"] = json!(report.map_or("", |r| r.command.as_str()));
            }
            say(reply);
        }
        ("serve", None, Some(port), None) => serve(port.get()),
        ("self-test", None, None, None) => self_test(),
        _ => stop("missing or surplus argument"),
    }
}

fn say(line: Value) {
    println!("{line}");
    // A reader on the other end of a pipe sees each line when it happens.
    let _ = std::io::stdout().flush();
}

fn call(handle: u64, request: &Value) -> Value {
    let request = request.to_string();
    let (mut text, mut length) = (std::ptr::null_mut(), 0);
    // SAFETY: the pointers are this function's own, and the answer is read before it is freed.
    unsafe {
        let status = couch_host_call(
            handle,
            request.as_ptr(),
            request.len(),
            &mut text,
            &mut length,
        );
        if status != OK {
            return json!({"status": status});
        }
        let answer = serde_json::from_slice(std::slice::from_raw_parts(text, length));
        couch_host_free(text, length);
        answer.expect("the answer is JSON")
    }
}

fn acquire() -> u64 {
    let mut handle = 0;
    // SAFETY: the pointer is this function's own.
    assert_eq!(unsafe { couch_host_acquire(ABI_VERSION, &mut handle) }, OK);
    handle
}

fn configure(handle: u64, host: &str, executable: &std::path::Path, port: u16) {
    let settings = std::env::temp_dir().join("couch-host-firewall-check");
    let configured = call(
        handle,
        &json!({"configure": {"name": "firewall-check", "host": host, "port": port,
            "executable": executable, "settings_dir": settings, "firewall": true}}),
    );
    assert_eq!(configured, json!({}), "configure");
    assert_eq!(couch_host_start(handle), OK);
}

fn poll(handle: u64) -> Value {
    let (mut text, mut length) = (std::ptr::null_mut(), 0);
    // SAFETY: the pointers are this function's own and the answer is read before it is freed.
    unsafe {
        assert_eq!(couch_host_poll(handle, &mut text, &mut length), OK);
        if text.is_null() {
            return Value::Null;
        }
        let changed = serde_json::from_slice(std::slice::from_raw_parts(text, length));
        couch_host_free(text, length);
        changed.expect("the changes are JSON")
    }
}

/// Reports the actual selection even when `state` asks through the C interface, on its thread.
struct ReportingNative;

impl System for ReportingNative {
    #[cfg(target_os = "linux")]
    fn linux(&self) -> Option<&dyn firewall::linux::System> {
        Native.linux()
    }

    fn supported(&self) -> bool {
        Native.supported()
    }

    fn network(&self, host: &str) -> Option<(Ipv4Addr, NonZeroU32)> {
        let selected = Native.network(host);
        eprintln!(
            "{}",
            json!({"address": selected.map(|(address, _)| address.to_string()),
            "index": selected.map(|(_, index)| index.get())})
        );
        selected
    }

    fn query(&self, script: &str, limit: Duration, cancel: &AtomicBool) -> Option<String> {
        Native.query(script, limit, cancel)
    }

    fn elevate(&self, script: &str, wait: Duration) -> Prompt {
        Native.elevate(script, wait)
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        Native.user_environment()
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        Native.user_framework()
    }
}

fn state(program: &str, port: u16, host: &str) {
    let handle = acquire();
    assert_eq!(use_firewall_system(handle, Arc::new(ReportingNative)), OK);
    configure(handle, host, program.as_ref(), port);
    assert_eq!(call(handle, &json!({"firewall": "read"})), json!({}));
    loop {
        // Consume the start notification before checking busy. A finish after that check
        // wakes the wait even if it happened before the call.
        poll(handle);
        let firewall = call(handle, &json!({"state": {}}))["firewall"].take();
        if firewall["busy"] == "" {
            say(firewall);
            break;
        }
        assert_eq!(couch_host_wait(handle, 60_000), OK);
    }
    assert_eq!(couch_host_release(handle), OK);
}

fn serve(port: u16) {
    let executable = std::env::current_exe().expect("this program has a path");
    let tcp = TcpListener::bind(("0.0.0.0", port)).unwrap_or_else(|error| {
        stop(&format!("TCP {port}: {error}"));
    });
    let udp = UdpSocket::bind(("0.0.0.0", port)).unwrap_or_else(|error| {
        stop(&format!("UDP {port}: {error}"));
    });

    let handle = acquire();
    let addresses = call(handle, &json!({"addresses": {}}));
    let host = addresses["addresses"][0]["address"]
        .as_str()
        .unwrap_or("127.0.0.1");
    configure(handle, host, &executable, port);
    assert_eq!(call(handle, &json!({"announce": true})), json!({}));

    say(json!({"path": executable, "pid": std::process::id(), "host": host, "port": port}));
    for owner in owners(port) {
        say(owner);
    }

    thread::spawn(move || {
        for stream in tcp.incoming() {
            let Ok(mut stream) = stream else { continue };
            let Ok(peer) = stream.peer_addr() else {
                continue;
            };
            say(json!({"accepted": peer.to_string()}));
            call(
                handle,
                &json!({"connected": {"address": peer.ip().to_string()}}),
            );
            thread::spawn(move || {
                let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
                let _ = stream.write_all(b"firewall-check\n");
                let _ = stream.read(&mut [0; 512]);
            });
        }
    });
    thread::spawn(move || {
        let mut buffer = [0; 2048];
        loop {
            let Ok((length, peer)) = udp.recv_from(&mut buffer) else {
                continue;
            };
            let text = String::from_utf8_lossy(&buffer[..length]);
            say(json!({"datagram": text, "from": peer.to_string()}));
            let _ = udp.send_to(b"firewall-check\n", peer);
        }
    });

    // Trouble messages, which the library hears on its own sockets.
    loop {
        assert_eq!(couch_host_wait(handle, 60_000), OK);
        if list(&poll(handle)["changed"])
            .iter()
            .any(|name| name == "trouble")
        {
            say(json!({"trouble": call(handle, &json!({"state": {}}))["trouble"]}));
        }
    }
}

/// The process that the system names as the owner of each socket on `port`.
#[cfg(windows)]
fn owners(port: u16) -> Vec<Value> {
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        GetExtendedTcpTable, GetExtendedUdpTable, TCP_TABLE_OWNER_PID_LISTENER, UDP_TABLE_OWNER_PID,
    };
    use windows_sys::Win32::Networking::WinSock::AF_INET;

    // Each table is a count and then rows of 32-bit values: the number of values in a row, and
    // where the local port and the owner are among them.
    let tables = [("tcp", 6, 2, 5), ("udp", 3, 1, 2)];
    let mut owners = Vec::new();
    for (socket, width, port_at, owner_at) in tables {
        let mut table = vec![0u32; 16 * 1024];
        let mut size = (table.len() * 4) as u32;
        // SAFETY: the table has `size` writable bytes.
        let status = unsafe {
            let data = table.as_mut_ptr().cast();
            if socket == "tcp" {
                GetExtendedTcpTable(
                    data,
                    &mut size,
                    0,
                    AF_INET.into(),
                    TCP_TABLE_OWNER_PID_LISTENER,
                    0,
                )
            } else {
                GetExtendedUdpTable(data, &mut size, 0, AF_INET.into(), UDP_TABLE_OWNER_PID, 0)
            }
        };
        if status != 0 {
            owners.push(json!({"socket": socket, "error": status}));
            continue;
        }
        for row in table[1..].chunks(width).take(table[0] as usize) {
            // The port is in network order in the low half.
            if u16::from_be(row[port_at] as u16) == port {
                owners.push(json!({"socket": socket, "port": port, "owner": row[owner_at]}));
            }
        }
    }
    owners
}

#[cfg(not(windows))]
fn owners(port: u16) -> Vec<Value> {
    ["tcp", "udp"]
        .map(|socket| json!({"socket": socket, "port": port, "owner": std::process::id()}))
        .into()
}

fn self_test() {
    let fixtures: Value = serde_json::from_str(FIXTURES).expect("the fixtures are JSON");
    let port = u16::try_from(fixtures["port"].as_u64().unwrap_or_default());
    let path = fixtures["path"].as_str().unwrap_or_default();
    let title = fixtures["name"].as_str().unwrap_or_default();
    let port = port.ok().and_then(NonZeroU16::new).expect("a fixture port");
    let target = Target::new(path, port, title);
    let index = NonZeroU32::new(19).unwrap();
    let shipped = [script::query(&target, index), script::fix(&target, index)];
    let cases = json!({"scripts": shipped, "cases": fixtures["cases"]});

    // A file, because all of it is too long for a command line. Nothing runs elevated.
    let file = std::env::temp_dir().join(format!("firewall-check-{}.json", std::process::id()));
    std::fs::write(&file, cases.to_string()).expect("the temporary folder can be written");
    let named = script::encoded(
        file.to_str()
            .expect("the temporary folder has a UTF-8 path"),
    );
    let text = format!(
        "{}\n{}\n{}\n$cases = '{named}'\n{SELF_TEST}",
        script::header(&target, index),
        script::report(),
        script::rules()
    );
    let root = std::env::var("SystemRoot").unwrap_or_else(|_| {
        stop("the self-test needs Windows: SystemRoot is not set");
    });
    let output = Command::new(format!(
        r"{root}\System32\WindowsPowerShell\v1.0\powershell.exe"
    ))
    .args([
        "-NoProfile",
        "-NonInteractive",
        "-EncodedCommand",
        &script::encoded(&text),
    ])
    .output();
    let _ = std::fs::remove_file(&file);
    let output = output.unwrap_or_else(|error| stop(&format!("powershell.exe: {error}")));
    let report: Value = script::decode(&String::from_utf8_lossy(&output.stdout))
        .and_then(|bytes| serde_json::from_slice(&bytes).ok())
        .unwrap_or_else(|| {
            eprintln!("{}", String::from_utf8_lossy(&output.stderr));
            stop("PowerShell gave no report");
        });

    let mut failures = Vec::new();
    // What is refused before any prompt.
    for (text, wanted) in [
        ("0", None),
        ("65536", None),
        ("text", None),
        ("13337", NonZeroU16::new(13337)),
    ] {
        let read = port_of(text);
        if read != wanted {
            failures.push(format!("the port {text:?} is read as {read:?}"));
        }
    }
    for (what, read, wanted) in [
        ("path", &report["path"], target.path()),
        ("name", &report["title"], target.title()),
    ] {
        if read != wanted {
            failures.push(format!("the {what} decodes to {read}"));
        }
    }
    for problem in list(&report["syntax"]) {
        failures.push(format!("a shipped script does not parse: {problem}"));
    }
    let id = fixtures["id"].as_str().unwrap_or_default();
    let cases = list(&fixtures["cases"]);
    let plans = list(&report["plans"]);
    for (at, case) in cases.iter().enumerate() {
        let expected = expected(case, id, target.title());
        let chosen = plans.get(at).map(chosen);
        if chosen.as_ref() != Some(&expected) {
            failures.push(format!(
                "{}: expected {expected}, got {}",
                case["case"],
                chosen.unwrap_or_default()
            ));
        }
    }
    for failure in &failures {
        println!("FAIL {failure}");
    }
    println!(
        "firewall self-test: {} cases, {} failures",
        cases.len(),
        failures.len()
    );
    exit(i32::from(!failures.is_empty()));
}

/// A list, which PowerShell may write as its one item alone.
fn list(value: &Value) -> Vec<Value> {
    match value {
        Value::Null => Vec::new(),
        Value::Array(items) => items.clone(),
        item => vec![item.clone()],
    }
}

/// A script's plan in the shape of [`expected`].
fn chosen(plan: &Value) -> Value {
    let rules: Vec<Value> = list(&plan["rules"])
        .iter()
        .map(|rule| {
            json!({"name": rule["name"], "displayName": rule["displayName"],
                "protocol": rule["protocol"], "profiles": list(&rule["profiles"])})
        })
        .collect();
    json!({"abort": plan["abort"], "disable": list(&plan["disable"]), "rules": rules})
}

fn expected(case: &Value, id: &str, title: &str) -> Value {
    let profiles = &case["plan"]["profiles"];
    let rules: Vec<Value> = ["TCP", "UDP"]
        .iter()
        .filter(|_| !list(profiles).is_empty())
        .map(|protocol| {
            json!({"name": format!("CouchHost-Inbound-{protocol}-{id}"),
                "displayName": format!("{title} co-op ({protocol})"), "protocol": protocol,
                "profiles": profiles})
        })
        .collect();
    json!({"abort": case["plan"]["abort"], "disable": case["plan"]["disable"], "rules": rules})
}
