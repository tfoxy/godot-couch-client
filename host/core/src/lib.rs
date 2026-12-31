//! The host library's core: one host per process behind a C interface.
//!
//! Every function returns a status (`OK` or an `E_*` value) and never unwinds into the caller.
//! `couch_host_acquire` gives each holder its own handle to the one host, and
//! `couch_host_release` ends that handle only. The last release stops and frees the host.
//! Handles are numbers, not pointers, and are never used again: a released or unknown one gets
//! `E_HANDLE`.
//!
//! Without `couch_host_start` there is no thread, socket or timer. A started host's thread sleeps
//! until it is asked to announce. A request about the firewall has a thread of its own while it
//! runs.
//!
//! The contract is `docs/host-library.md`.

mod address;
mod announce;
mod codec;
/// Public for `examples/firewall-check`; no part of the C interface.
#[doc(hidden)]
pub mod firewall;
mod identity;
mod os;
mod request;
mod udp;

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::c_char;
use std::num::NonZeroU16;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use serde_json::{json, Value};

use announce::{Announcer, Game, Net};
use firewall::job::{self, Reading, Work};
use firewall::{Native, System, Target};
use request::{Facts, Request};

/// The version of the C interface. A caller built against another one gets no handle.
pub const ABI_VERSION: u32 = 1;
/// The largest request or answer of `couch_host_call`, in bytes.
pub const MAX_JSON: usize = 64 * 1024;

pub const OK: i32 = 0;
pub const E_NULL: i32 = 1;
pub const E_TOO_LONG: i32 = 2;
pub const E_UTF8: i32 = 3;
pub const E_REQUEST: i32 = 4;
pub const E_ABI: i32 = 5;
pub const E_HANDLE: i32 = 6;
pub const E_STARTED: i32 = 7;
pub const E_IO: i32 = 8;
pub const E_INTERNAL: i32 = 9;

/// The thread of a started host. Dropping `wake` ends it.
struct Running {
    wake: mpsc::Sender<()>,
    thread: JoinHandle<()>,
}

impl Running {
    /// Has the thread look at the board again.
    fn wake(&self) {
        // It listens until `wake` is dropped.
        let _ = self.wake.send(());
    }
}

/// What one handle has not been told yet.
#[derive(Default)]
struct Holder {
    /// Members of the state that changed since this holder's last poll.
    changed: BTreeSet<&'static str>,
    /// The host stopped since this holder's last wait.
    stopped: bool,
    /// A wait of this holder is asleep.
    #[cfg(test)]
    waiting: bool,
}

/// What the host's thread shares with the calls. The thread takes this lock and no other, so that
/// a call may end and join it while holding [`PROCESS`].
struct Board {
    /// The live handles. There is a host exactly while there is one.
    holders: BTreeMap<u64, Holder>,
    /// How often the host was stopped, for the waits of one holder on several threads.
    stops: u64,
    announcer: Announcer,
    firewall: job::Shared,
}

impl Board {
    /// Marks a member of the state as changed for every holder and wakes the waits.
    fn changed(&mut self, name: &'static str) {
        for holder in self.holders.values_mut() {
            holder.changed.insert(name);
        }
        WOKEN.notify_all();
    }

    fn tick(&mut self, now: Instant) {
        if self.announcer.tick(now) {
            self.changed("trouble");
        }
    }

    /// Drops the old rows. A stopped host has no thread to do it, so `poll` and `wait` do.
    fn expire(&mut self, now: Instant) {
        if self.announcer.expire(now) {
            self.changed("trouble");
        }
    }

    fn set_announcing(&mut self, on: bool) {
        if self.announcer.announcing() != on {
            self.announcer.set_announcing(on);
            self.changed("announcing");
        }
    }
}

static BOARD: Mutex<Board> = Mutex::new(Board {
    holders: BTreeMap::new(),
    stops: 0,
    announcer: Announcer::new(),
    firewall: job::Shared::new(),
});
/// Notified, with `BOARD`, when a `couch_host_wait` may have a reason to return.
static WOKEN: Condvar = Condvar::new();

fn board() -> MutexGuard<'static, Board> {
    BOARD.lock().unwrap_or_else(PoisonError::into_inner)
}

struct Host {
    net: Arc<dyn Net>,
    /// What the last `configure` said.
    facts: Option<Facts>,
    /// The identifier read from the settings folder of `facts`, once one is needed.
    id: Option<String>,
    running: Option<Running>,
    firewall: Arc<dyn System>,
    /// The last reading's thread, until it is joined.
    reading: Option<Reading>,
}

impl Host {
    fn new() -> Self {
        Self {
            net: Arc::new(udp::System),
            facts: None,
            id: None,
            running: None,
            firewall: Arc::new(Native),
            reading: None,
        }
    }

    fn configure(&mut self, facts: Facts) {
        let folder = self.facts.as_ref().map(|old| &old.settings_dir);
        if folder != Some(&facts.settings_dir) {
            self.id = None;
        }
        let asked = self.asked_about();
        self.facts = Some(facts);
        if asked.is_some() && asked != self.asked_about() {
            let mut board = board();
            if board.firewall.forget() {
                board.changed("firewall");
            }
        }
        if board().announcer.announcing() {
            self.name_game();
        }
    }

    /// The game that the firewall is asked about, or `None` when the mod has not named one or
    /// wants no reading of it.
    fn target(&self) -> Option<Target> {
        let facts = self.facts.as_ref().filter(|facts| facts.firewall)?;
        let port = NonZeroU16::new(facts.port)?;
        let mut target = Target::new(facts.executable.to_str()?, port, &facts.title);
        target.udp_ports.clone_from(&facts.udp_ports);
        Some(target)
    }

    /// The program, port and host address that a firewall request is about.
    fn asked_about(&self) -> Option<(String, u16, Vec<u16>, String)> {
        let target = self.target()?;
        let host = self.facts.as_ref()?.host.clone();
        Some((
            target.path().to_owned(),
            target.port(),
            target.udp_ports,
            host,
        ))
    }

    /// Reads or changes the firewall on a thread of its own. It does nothing while one runs.
    fn ask_firewall(&mut self, work: Work) -> i32 {
        if self.running.is_none() {
            return E_REQUEST;
        }
        let (Some(target), Some(facts)) = (self.target(), self.facts.as_ref()) else {
            return OK;
        };
        let host = facts.host.clone();
        if !self.firewall.supported() || board().firewall.busy() {
            return OK;
        }
        // Two changes at once could each remove the rule that the other has just made.
        if work == Work::Fix && self.firewall.changing() {
            return OK;
        }
        // The earlier one has said its last word.
        self.end_reading();
        if work == Work::Fix && !self.firewall.pin() {
            let mut board = board();
            let subject = board.firewall.begin(work);
            board.firewall.end(work, subject, None, "unknown");
            board.changed("firewall");
            return OK;
        }
        let subject = {
            let mut board = board();
            let subject = board.firewall.begin(work);
            board.changed("firewall");
            subject
        };
        let done = move |report, result| {
            let mut board = board();
            board.firewall.end(work, subject, report, result);
            board.changed("firewall");
        };
        match job::spawn(Arc::clone(&self.firewall), target, host, work, done) {
            Ok(reading) => {
                self.reading = reading;
                OK
            }
            Err(_) => {
                let mut board = board();
                board.firewall.end(work, subject, None, "");
                board.changed("firewall");
                E_IO
            }
        }
    }

    /// Ends the last reading, when there is one, and joins its thread.
    fn end_reading(&mut self) {
        if let Some(reading) = self.reading.take() {
            reading.end();
        }
    }

    /// The identifier, or `None` before `configure` has named the folder that holds it.
    fn id(&mut self) -> Option<&str> {
        if self.id.is_none() {
            self.id = identity::load(&self.facts.as_ref()?.settings_dir);
        }
        self.id.as_deref()
    }

    /// The reply to a discovery probe, or `None` before the mod has said where its game is.
    fn reply(&mut self) -> Option<String> {
        let id = self.id().map(str::to_owned);
        let facts = self.facts.as_ref()?;
        Some(codec::reply(
            &facts.host,
            facts.port,
            facts.url.as_deref(),
            Some(&facts.name),
            id.as_deref(),
        ))
    }

    /// Gives the announcer what it says of the game, as the facts are now.
    fn name_game(&mut self) {
        let id = self.id().map(str::to_owned);
        let game = self.facts.as_ref().zip(id).map(|(facts, id)| Game {
            id,
            port: facts.port,
            name: facts.name.clone(),
        });
        board().announcer.set_game(game);
        if let Some(running) = &self.running {
            running.wake();
        }
    }

    /// `false` when the host is not started, so it cannot announce.
    fn announce(&mut self, on: bool) -> bool {
        if on && self.running.is_none() {
            return false;
        }
        board().set_announcing(on);
        if on {
            self.name_game();
        }
        true
    }

    fn state(&mut self) -> Value {
        let id = self.id().unwrap_or_default().to_owned();
        let board = board();
        let trouble: Vec<Value> = board
            .announcer
            .rows(Instant::now())
            .into_iter()
            .map(|(address, code, age)| {
                json!({"address": address.to_string(), "code": code, "age_s": age})
            })
            .collect();
        json!({
            "id": id,
            "announcing": board.announcer.announcing(),
            "trouble": trouble,
            "firewall": board.firewall.state(),
        })
    }

    /// Ends the thread and every socket before returning. `false` when it was not started.
    fn halt(&mut self) -> bool {
        let Some(running) = self.running.take() else {
            return false;
        };
        drop(running.wake);
        let _ = running.thread.join();
        board().set_announcing(false);
        true
    }
}

struct Process {
    last_handle: u64,
    host: Option<Host>,
}

static PROCESS: Mutex<Process> = Mutex::new(Process {
    last_handle: 0,
    host: None,
});

fn lock() -> MutexGuard<'static, Process> {
    PROCESS.lock().unwrap_or_else(PoisonError::into_inner)
}

fn guard(body: impl FnOnce() -> i32) -> i32 {
    catch_unwind(AssertUnwindSafe(body)).unwrap_or(E_INTERNAL)
}

/// Runs `body` with the host, when `handle` is one of its holders' live handles.
fn with_host(handle: u64, body: impl FnOnce(&mut Host) -> i32) -> i32 {
    match lock().host.as_mut() {
        Some(host) if board().holders.contains_key(&handle) => body(host),
        _ => E_HANDLE,
    }
}

/// The host's thread: it reads the adapters, ticks the announcer and sleeps until it is due or
/// woken, and for good while there is nothing to announce or to forget.
fn run(net: Arc<dyn Net>, woken: mpsc::Receiver<()>) {
    loop {
        let now = Instant::now();
        if board().announcer.wants_adapters(now) {
            // Without the lock: the system can take a moment.
            let adapters = net.adapters();
            board().announcer.set_adapters(now, adapters, &*net);
        }
        let wait = {
            let mut board = board();
            let now = Instant::now();
            board.tick(now);
            board.announcer.wait(now)
        };
        let ended = match wait {
            Some(time) => woken.recv_timeout(time) == Err(RecvTimeoutError::Disconnected),
            None => woken.recv().is_err(),
        };
        if ended {
            break;
        }
    }
}

fn start(net: Arc<dyn Net>) -> std::io::Result<Running> {
    let (wake, woken) = mpsc::channel();
    let thread = thread::Builder::new()
        .name("couch-host".into())
        .spawn(move || run(net, woken))?;
    Ok(Running { wake, thread })
}

/// Gives `text` to the caller, who returns it with `couch_host_free`.
///
/// # Safety
/// `out` and `length` are writable.
unsafe fn hand_over(text: String, out: *mut *mut u8, length: *mut usize) {
    let bytes = text.into_bytes().into_boxed_slice();
    *length = bytes.len();
    *out = Box::into_raw(bytes).cast::<u8>();
}

#[no_mangle]
pub extern "C" fn couch_host_abi_version() -> u32 {
    ABI_VERSION
}

/// A NUL-terminated English reason for a status. It stays valid and is not freed.
#[no_mangle]
pub extern "C" fn couch_host_reason(status: i32) -> *const c_char {
    match status {
        OK => c"ok",
        E_NULL => c"a required pointer is null",
        E_TOO_LONG => c"the text is too long",
        E_UTF8 => c"the text is not valid UTF-8",
        E_REQUEST => c"not a request this library knows",
        E_ABI => c"the host library has another ABI version than the caller",
        E_HANDLE => c"the handle is released or unknown",
        E_STARTED => c"the host is already started",
        E_IO => c"the host could not open its socket or thread",
        E_INTERNAL => c"internal error in the host library",
        _ => c"unknown status",
    }
    .as_ptr()
}

/// Gives a new handle to the process's only host, creating the host for the first one.
///
/// # Safety
/// `handle` is null or writable. It receives 0 unless the result is `OK`.
#[no_mangle]
pub unsafe extern "C" fn couch_host_acquire(abi_version: u32, handle: *mut u64) -> i32 {
    guard(|| {
        if handle.is_null() {
            return E_NULL;
        }
        *handle = 0;
        if abi_version != ABI_VERSION {
            return E_ABI;
        }
        let mut process = lock();
        process.last_handle += 1;
        let new = process.last_handle;
        process.host.get_or_insert_with(Host::new);
        board().holders.insert(new, Holder::default());
        *handle = new;
        OK
    })
}

/// Starts the host's thread. A second start is `E_STARTED`.
#[no_mangle]
pub extern "C" fn couch_host_start(handle: u64) -> i32 {
    guard(|| {
        with_host(handle, |host| {
            if host.running.is_some() {
                return E_STARTED;
            }
            match start(Arc::clone(&host.net)) {
                Ok(running) => {
                    host.running = Some(running);
                    OK
                }
                Err(_) => E_IO,
            }
        })
    })
}

/// Answers one UTF-8 JSON request of `length` bytes, without a terminator.
///
/// # Safety
/// `request` is null or readable for `length` bytes. `response` and `response_length` are null or
/// writable; they receive null and 0 unless the result is `OK`.
#[no_mangle]
pub unsafe extern "C" fn couch_host_call(
    handle: u64,
    request: *const u8,
    length: usize,
    response: *mut *mut u8,
    response_length: *mut usize,
) -> i32 {
    guard(|| {
        if response.is_null() || response_length.is_null() {
            return E_NULL;
        }
        *response = std::ptr::null_mut();
        *response_length = 0;
        if request.is_null() {
            return E_NULL;
        }
        if length > MAX_JSON {
            return E_TOO_LONG;
        }
        let status = with_host(handle, |_| OK);
        if status != OK {
            return status;
        }
        let Ok(request) = std::str::from_utf8(std::slice::from_raw_parts(request, length)) else {
            return E_UTF8;
        };
        match answer(handle, request) {
            Ok(text) if text.len() > MAX_JSON => E_TOO_LONG,
            Ok(text) => {
                hand_over(text, response, response_length);
                OK
            }
            Err(status) => status,
        }
    })
}

/// The host's part of a request; `request` holds what needs no host.
fn answer(handle: u64, request: &str) -> Result<String, i32> {
    match Request::parse(request).ok_or(E_REQUEST)? {
        Request::Configure(facts) => {
            let status = with_host(handle, |host| {
                host.configure(facts);
                OK
            });
            match status {
                OK => Ok("{}".into()),
                status => Err(status),
            }
        }
        Request::Discovery(datagram) => {
            let mut reply = None;
            let status = with_host(handle, |host| {
                if codec::is_probe(&datagram) {
                    reply = host.reply();
                }
                OK
            });
            match status {
                OK => Ok(json!({ "reply": reply }).to_string()),
                status => Err(status),
            }
        }
        Request::Announce(on) => {
            let status = with_host(
                handle,
                |host| {
                    if host.announce(on) {
                        OK
                    } else {
                        E_REQUEST
                    }
                },
            );
            match status {
                OK => Ok("{}".into()),
                status => Err(status),
            }
        }
        Request::Connected(address) => {
            let status = with_host(handle, |_| {
                let mut board = board();
                if board.announcer.connected(Instant::now(), address) {
                    board.changed("trouble");
                }
                OK
            });
            match status {
                OK => Ok("{}".into()),
                status => Err(status),
            }
        }
        Request::Firewall(work) => match with_host(handle, |host| host.ask_firewall(work)) {
            OK => Ok("{}".into()),
            status => Err(status),
        },
        Request::State => {
            let mut state = Value::Null;
            let status = with_host(handle, |host| {
                state = host.state();
                OK
            });
            match status {
                OK => Ok(state.to_string()),
                status => Err(status),
            }
        }
        Request::Addresses => Ok(request::addresses()),
        Request::Rank(adapters) => Ok(request::rank(&adapters)),
        Request::JoinLink { address, port } => request::join_link(&address, port),
        Request::Qr(text) => request::qr(&text),
    }
}

/// Gives this holder what changed since its last poll, as `{"changed":["trouble"]}`. With no
/// change the result is `OK`, null and 0.
///
/// # Safety
/// `text` and `length` are null or writable.
#[no_mangle]
pub unsafe extern "C" fn couch_host_poll(
    handle: u64,
    text: *mut *mut u8,
    length: *mut usize,
) -> i32 {
    guard(|| {
        if text.is_null() || length.is_null() {
            return E_NULL;
        }
        *text = std::ptr::null_mut();
        *length = 0;
        with_host(handle, |_| {
            let mut board = board();
            board.expire(Instant::now());
            let Some(holder) = board.holders.get_mut(&handle) else {
                return E_HANDLE;
            };
            if !holder.changed.is_empty() {
                let changed = std::mem::take(&mut holder.changed);
                hand_over(json!({ "changed": changed }).to_string(), text, length);
            }
            OK
        })
    })
}

/// Blocks until this holder has a change to poll, `timeout_ms` is over or the host has stopped,
/// all of which give `OK`, or until the handle is released, which gives `E_HANDLE`. A change or a
/// stop that happened before the call ends it at once. Other calls run meanwhile.
#[no_mangle]
pub extern "C" fn couch_host_wait(handle: u64, timeout_ms: u32) -> i32 {
    guard(|| {
        let deadline = Instant::now() + Duration::from_millis(timeout_ms.into());
        let mut board = board();
        let stops = board.stops;
        loop {
            let now = Instant::now();
            board.expire(now);
            let next_row = board.announcer.expires_in(now);
            let stopped_meanwhile = board.stops != stops;
            let Some(holder) = board.holders.get_mut(&handle) else {
                return E_HANDLE;
            };
            let stopped = std::mem::take(&mut holder.stopped) || stopped_meanwhile;
            let left = deadline.saturating_duration_since(now);
            if stopped || !holder.changed.is_empty() || left.is_zero() {
                return OK;
            }
            #[cfg(test)]
            {
                holder.waiting = true;
            }
            // No one notifies when a row gets old.
            let sleep = next_row.map_or(left, |next| next.min(left));
            board = WOKEN
                .wait_timeout(board, sleep)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    })
}

/// Returns a text of `call` or `poll`, with the length they gave. Null does nothing.
///
/// # Safety
/// `text` is null, or a pointer and length from `call` or `poll` that were not freed before.
#[no_mangle]
pub unsafe extern "C" fn couch_host_free(text: *mut u8, length: usize) {
    if !text.is_null() {
        drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(
            text, length,
        )));
    }
}

/// Ends the thread, for every holder. Stopping a stopped host is `OK`.
#[no_mangle]
pub extern "C" fn couch_host_stop(handle: u64) -> i32 {
    guard(|| {
        with_host(handle, |host| {
            if host.halt() {
                let mut board = board();
                board.stops += 1;
                for holder in board.holders.values_mut() {
                    holder.stopped = true;
                }
                WOKEN.notify_all();
            }
            OK
        })
    })
}

/// Ends one handle. The last release stops and frees the host.
#[no_mangle]
pub extern "C" fn couch_host_release(handle: u64) -> i32 {
    guard(|| {
        let mut process = lock();
        let last = {
            let mut board = board();
            if board.holders.remove(&handle).is_none() {
                return E_HANDLE;
            }
            board.holders.is_empty()
        };
        if last {
            if let Some(mut host) = process.host.take() {
                host.halt();
                // A change is not waited for: see `firewall::job`.
                host.end_reading();
            }
            // The next host starts with nothing, not even the rows. A change still running
            // keeps it busy, and its outcome is not for that host.
            let mut board = board();
            board.announcer = Announcer::new();
            board.firewall.forget();
        }
        WOKEN.notify_all();
        OK
    })
}

/// For the firewall examples: the host of `handle` asks `system` about the firewall.
#[doc(hidden)]
pub fn use_firewall_system(handle: u64, system: Arc<dyn firewall::System>) -> i32 {
    with_host(handle, |host| {
        host.firewall = system;
        OK
    })
}

#[cfg(test)]
mod tests;
