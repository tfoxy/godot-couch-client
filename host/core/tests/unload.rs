//! Unloading the library while a change waits for the Windows prompt, with the stand-in of
//! `examples/firewall-standin`, which `cargo test` builds.

#![cfg(target_os = "linux")]

use std::ffi::{c_void, CStr, CString};
use std::os::unix::ffi::OsStrExt;
use std::path::PathBuf;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{json, Value};

fn library() -> CString {
    // The test is in `<target>/debug/deps`, and the stand-in in `<target>/debug/examples`.
    let mut path: PathBuf = std::env::current_exe().unwrap();
    path.pop();
    path.pop();
    path.push("examples/libfirewall_standin.so");
    assert!(path.is_file(), "`cargo test` builds {}", path.display());
    CString::new(path.as_os_str().as_bytes()).unwrap()
}

/// The functions of a loaded stand-in.
#[derive(Clone, Copy)]
struct Loaded {
    handle: *mut c_void,
}

impl Loaded {
    fn open(path: &CStr) -> Self {
        // SAFETY: the path is a text.
        let handle = unsafe { libc::dlopen(path.as_ptr(), libc::RTLD_NOW | libc::RTLD_LOCAL) };
        assert!(!handle.is_null(), "the stand-in loads");
        Self { handle }
    }

    fn close(self) {
        // SAFETY: the handle is from `open`, and no function of it is used after this.
        assert_eq!(unsafe { libc::dlclose(self.handle) }, 0);
    }

    /// # Safety
    /// `T` is the type of the function of that name.
    unsafe fn function<T: Copy>(self, name: &CStr) -> T {
        let found = libc::dlsym(self.handle, name.as_ptr());
        assert!(!found.is_null(), "{name:?}");
        std::mem::transmute_copy(&found)
    }

    fn acquire(self) -> u64 {
        type Acquire = unsafe extern "C" fn(u32, *mut u64) -> i32;
        let mut handle = 0;
        // SAFETY: the type is that of the function, and the pointer is this function's own.
        let status = unsafe {
            self.function::<Acquire>(c"couch_host_acquire")(
                couch_host_core::ABI_VERSION,
                &mut handle,
            )
        };
        assert_eq!(status, 0);
        handle
    }

    fn with_handle(self, name: &CStr, handle: u64) {
        type Function = unsafe extern "C" fn(u64) -> i32;
        // SAFETY: `start` and `release` have this type.
        assert_eq!(unsafe { self.function::<Function>(name)(handle) }, 0);
    }

    fn call(self, handle: u64, request: Value) -> Value {
        type Call = unsafe extern "C" fn(u64, *const u8, usize, *mut *mut u8, *mut usize) -> i32;
        type Free = unsafe extern "C" fn(*mut u8, usize);
        let request = request.to_string();
        let (mut text, mut length) = (std::ptr::null_mut(), 0);
        // SAFETY: the types are those of the functions; the answer is read before it is freed.
        unsafe {
            let status = self.function::<Call>(c"couch_host_call")(
                handle,
                request.as_ptr(),
                request.len(),
                &mut text,
                &mut length,
            );
            assert_eq!(status, 0, "{request}");
            let answer = serde_json::from_slice(std::slice::from_raw_parts(text, length)).unwrap();
            self.function::<Free>(c"couch_host_free")(text, length);
            answer
        }
    }

    /// A started host with the stand-in, whose prompt `prompt` answers.
    fn host(self, prompt: i32) -> u64 {
        type Install = unsafe extern "C" fn(u64, i32) -> i32;
        let handle = self.acquire();
        // SAFETY: the type is that of the stand-in's function.
        let status = unsafe { self.function::<Install>(c"standin_install")(handle, prompt) };
        assert_eq!(status, 0);
        let folder = settings();
        let facts = json!({"name": "Game", "host": "192.168.1.5", "port": 13337,
            "executable": "/games/game", "settings_dir": folder, "firewall": true});
        assert_eq!(self.call(handle, json!({ "configure": facts })), json!({}));
        self.with_handle(c"couch_host_start", handle);
        handle
    }

    fn firewall(self, handle: u64) -> Value {
        self.call(handle, json!({"state": {}}))["firewall"].take()
    }

    fn prompts(self) -> u32 {
        type Prompts = unsafe extern "C" fn() -> u32;
        // SAFETY: the type is that of the stand-in's function.
        unsafe { self.function::<Prompts>(c"standin_prompts")() }
    }
}

/// A folder of this run's own for the host's settings, beside the test program.
fn settings() -> PathBuf {
    std::env::current_exe()
        .unwrap()
        .with_file_name(format!("unload-settings-{}", std::process::id()))
}

/// Whether the file is still mapped after one more `dlclose` that leaves it without a user. glibc
/// puts an unload off while a thread holds thread-local data of the library, and does it at a
/// later `dlclose`: without that close and the look at the map, a library that is about to go
/// would pass for one that stays.
fn stays_mapped(path: &CStr) -> bool {
    // SAFETY: with `NOLOAD` this loads nothing; the handle it gives is closed again.
    unsafe {
        let handle = libc::dlopen(path.as_ptr(), libc::RTLD_LAZY | libc::RTLD_NOLOAD);
        if handle.is_null() {
            return false;
        }
        assert_eq!(libc::dlclose(handle), 0);
    }
    let maps = std::fs::read_to_string("/proc/self/maps").unwrap();
    maps.contains(path.to_str().unwrap())
}

fn wait_until(what: &str, mut done: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(30);
    while !done() {
        assert!(Instant::now() < deadline, "{what}");
        thread::sleep(Duration::from_millis(5));
    }
}

/// The threads of the library that do a firewall's work.
fn firewall_threads() -> usize {
    std::fs::read_dir("/proc/self/task")
        .unwrap()
        .filter_map(|task| std::fs::read_to_string(task.ok()?.path().join("comm")).ok())
        // Linux keeps 15 bytes of a thread's name.
        .filter(|name| name.starts_with("couch-host-fire"))
        .count()
}

/// Runs `body` on a thread that ends with it: what a thread has used of a library can keep the
/// library loaded until the thread ends, which would hide a missing pin.
fn on_its_own_thread<T: Send>(body: impl FnOnce() -> T + Send) -> T {
    thread::scope(|scope| scope.spawn(body).join().unwrap())
}

#[test]
fn a_library_unloaded_during_the_prompt_stays_until_the_change_ends() {
    let path = library();
    let mut pipe = [0; 2];
    // SAFETY: the array takes the two descriptors.
    assert_eq!(unsafe { libc::pipe(pipe.as_mut_ptr()) }, 0);
    let [prompt, answer] = pipe;

    on_its_own_thread(|| {
        let library = Loaded::open(&path);
        let handle = library.host(prompt);
        assert_eq!(library.call(handle, json!({"firewall": "fix"})), json!({}));
        assert_eq!(library.firewall(handle)["busy"], "fix");
        wait_until("the prompt shows", || library.prompts() == 1);
        // The last release does not wait for the prompt, and neither does unloading.
        library.with_handle(c"couch_host_release", handle);
        library.close();
    });
    assert!(stays_mapped(&path), "a change pins the library");

    on_its_own_thread(|| {
        let library = Loaded::open(&path);
        let handle = library.host(prompt);
        let busy = json!({"verdict": "unknown", "system": "", "command": "", "blocking": [], "allowed": [], "networks": [],
            "busy": "fix", "result": ""});
        assert_eq!(library.firewall(handle), busy);
        assert_eq!(library.call(handle, json!({"firewall": "fix"})), json!({}));
        assert_eq!(library.prompts(), 1, "refused as busy");

        // SAFETY: one byte from a buffer of one.
        assert_eq!(unsafe { libc::write(answer, b"y".as_ptr().cast(), 1) }, 1);
        wait_until("the change ends", || firewall_threads() == 0);
        // The result belongs to the host that asked.
        let idle = json!({"verdict": "unknown", "system": "", "command": "", "blocking": [], "allowed": [], "networks": [],
            "busy": "", "result": ""});
        assert_eq!(library.firewall(handle), idle);
        library.with_handle(c"couch_host_release", handle);
        library.close();
    });
    // No thread runs and none holds a use of it, so only the pin keeps it now.
    assert!(stays_mapped(&path), "the pin holds until the process ends");

    std::fs::remove_dir_all(settings()).unwrap();

    // SAFETY: both descriptors are this test's own.
    unsafe {
        libc::close(prompt);
        libc::close(answer);
    }
}
