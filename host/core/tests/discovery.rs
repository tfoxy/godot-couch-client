//! `discovery` and the identifier in the settings folder, through the C interface.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

use couch_host_core::*;
use serde_json::{json, Value};

const PROBE: &str = r#"{"t":"couchcoop-discover","v":1}"#;

/// The tests configure the process's one host, so they take turns.
fn turn() -> MutexGuard<'static, ()> {
    static TURN: Mutex<()> = Mutex::new(());
    TURN.lock().unwrap_or_else(PoisonError::into_inner)
}

/// An empty folder of one test's own, under the build's folder.
fn folder(name: &str) -> PathBuf {
    let path = Path::new(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("discovery-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&path);
    fs::create_dir_all(&path).unwrap();
    path
}

/// A holder of its own, released when dropped.
struct Holder(u64);

impl Holder {
    fn new() -> Self {
        let mut handle = 0;
        assert_eq!(unsafe { couch_host_acquire(ABI_VERSION, &mut handle) }, OK);
        Self(handle)
    }

    fn call(&self, request: &Value) -> Value {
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
        assert_eq!(status, OK, "{request}");
        let value =
            serde_json::from_slice(unsafe { std::slice::from_raw_parts(text, length) }).unwrap();
        unsafe { couch_host_free(text, length) };
        value
    }

    fn configure(&self, settings: &Path) {
        let executable = std::env::current_exe().unwrap();
        let facts = json!({"name": "Living room", "host": "192.168.1.5", "port": 13337,
            "executable": executable, "settings_dir": settings, "firewall": false});
        assert_eq!(self.call(&json!({ "configure": facts })), json!({}));
    }

    /// The reply to a probe.
    fn reply(&self) -> String {
        let answer = self.call(&json!({"discovery": {"datagram": PROBE}}));
        answer["reply"].as_str().expect("a reply").to_owned()
    }

    /// The identifier of the reply to a probe, which is all else as the facts say.
    fn id(&self) -> String {
        let reply = self.reply();
        let start = concat!(
            r#"{"t":"couchcoop-host","v":1,"host":"192.168.1.5","port":13337,"#,
            r#""url":null,"name":"Living room","id":""#
        );
        let id = reply
            .strip_prefix(start)
            .and_then(|rest| rest.strip_suffix("\"}"));
        let id = id.unwrap_or_else(|| panic!("{reply}")).to_owned();
        assert_eq!(id.len(), 32, "{reply}");
        assert!(
            id.bytes().all(|b| b"0123456789abcdef".contains(&b)),
            "{reply}"
        );
        id
    }
}

impl Drop for Holder {
    fn drop(&mut self) {
        couch_host_release(self.0);
    }
}

/// What a host that starts anew reads or makes in `settings`.
fn id_of_a_new_host(settings: &Path) -> String {
    let holder = Holder::new();
    holder.configure(settings);
    holder.id()
}

fn files(folder: &Path) -> Vec<String> {
    let entries = fs::read_dir(folder).unwrap();
    entries
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect()
}

#[test]
fn only_a_probe_to_a_configured_host_gets_a_reply() {
    let _turn = turn();
    let settings = folder("probe");
    let holder = Holder::new();
    let ask = |datagram: &str| holder.call(&json!({"discovery": {"datagram": datagram}}));
    assert_eq!(ask(PROBE), json!({"reply": null}));
    holder.configure(&settings);
    assert_eq!(ask("hello"), json!({"reply": null}));
    // Nothing is written before a reply needs it.
    assert_eq!(files(&settings), Vec::<String>::new());
    holder.id();
}

#[test]
fn the_identifier_stays_with_its_folder() {
    let _turn = turn();
    // The library makes a folder that is missing.
    let first = folder("first").join("settings");
    let second = folder("second");
    let id = id_of_a_new_host(&first);
    assert_eq!(files(&first), ["couch-host.json"]);
    assert_eq!(id_of_a_new_host(&first), id, "after a restart");
    let other = id_of_a_new_host(&second);
    assert_ne!(other, id);

    // One host that is told of another folder takes that folder's.
    let holder = Holder::new();
    holder.configure(&first);
    assert_eq!(holder.id(), id);
    holder.configure(&second);
    assert_eq!(holder.id(), other);
}

#[test]
fn a_file_that_cannot_be_read_as_one_is_replaced_once() {
    let _turn = turn();
    let settings = folder("malformed");
    let file = settings.join("couch-host.json");
    let upper = format!(r#"{{"id":"{}"}}"#, "A".repeat(32));
    // A good object that goes on past what is read of the file, to a byte that spoils it.
    let object = format!(r#"{{"id":"{}"}}"#, "a".repeat(32));
    let long = format!("{object:<4096}x");
    for bad in ["", "not json", "{}", r#"{"id":"short"}"#, &upper, &long] {
        fs::write(&file, bad).unwrap();
        let id = id_of_a_new_host(&settings);
        let kept: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
        assert_eq!(kept, json!({ "id": id }), "{bad}");
        assert_eq!(id_of_a_new_host(&settings), id, "{bad}");
        assert_eq!(files(&settings), ["couch-host.json"], "{bad}");
    }
}

#[test]
fn a_folder_that_cannot_be_written_gives_an_identifier_for_the_process() {
    let _turn = turn();
    let parent = folder("unwritable");
    // A file where a folder should be, which no user can write into.
    let file = parent.join("file");
    fs::write(&file, "").unwrap();
    let id = id_of_a_new_host(&file.join("a"));
    assert_eq!(id_of_a_new_host(&file.join("a")), id);
    assert_eq!(id_of_a_new_host(&file.join("b")), id);
    assert_eq!(files(&parent), ["file"]);
}
