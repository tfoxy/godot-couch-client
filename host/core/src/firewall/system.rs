//! The real [`System`]: Windows PowerShell or the Linux host tools.

use std::io::Read;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::thread;
use std::time::{Duration, Instant};

use super::{Prompt, System};

/// Keep room for every Base64 report that fit in 1 MiB without display names. A name adds
/// at most 256 UTF-16 units of up to six JSON bytes each, plus its key, before encoding.
const MAX_REPORT: u64 = 16 * 1024 * 1024;
/// How often a running process is looked at for `cancel`.
const LOOK: Duration = Duration::from_millis(50);
/// How long the pipe of a process that has ended may take to close.
const CLOSE: Duration = Duration::from_secs(1);

/// The system this library runs on.
pub struct Native;

#[cfg(windows)]
impl System for Native {
    fn query(&self, script: &str, limit: Duration, cancel: &AtomicBool) -> Option<String> {
        use std::os::windows::process::CommandExt;

        use windows_sys::Win32::System::Threading::CREATE_NO_WINDOW;

        let (powershell, folder) = windows::powershell()?;
        let mut command = Command::new(powershell);
        // As written, so that the unelevated reading runs the same way as the elevated change.
        command
            .raw_arg(super::script::command_line(script))
            .current_dir(folder)
            .creation_flags(CREATE_NO_WINDOW);
        let report = output(command, limit, cancel)?;
        String::from_utf8(super::script::decode(&report)?).ok()
    }

    fn elevate(&self, script: &str, wait: Duration) -> Prompt {
        windows::elevate(&super::script::command_line(script), wait)
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        windows::user_environment()
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        windows::user_framework()
    }

    fn changing(&self) -> bool {
        windows::changing()
    }
}

#[cfg(not(windows))]
impl System for Native {
    fn supported(&self) -> bool {
        cfg!(target_os = "linux")
    }

    #[cfg(target_os = "linux")]
    fn linux(&self) -> Option<&dyn super::linux::System> {
        Some(self)
    }

    #[cfg(target_os = "linux")]
    fn changing(&self) -> bool {
        super::linux::changing()
    }

    fn query(&self, _: &str, _: Duration, _: &AtomicBool) -> Option<String> {
        None
    }

    fn elevate(&self, _: &str, _: Duration) -> Prompt {
        Prompt::NotShown
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        None
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        None
    }
}

/// Keeps the file that holds this code loaded until the process ends.
#[cfg(any(target_os = "linux", target_os = "macos"))]
pub(super) fn pin_library() -> bool {
    let own = pin_library as fn() -> bool as *const libc::c_void;
    // SAFETY: `dladdr` fills the struct that it is given, and its file name stays valid while
    // this code is loaded. The handle is kept for good.
    unsafe {
        let mut info: libc::Dl_info = std::mem::zeroed();
        libc::dladdr(own, &mut info) != 0
            && !info.dli_fname.is_null()
            && !libc::dlopen(
                info.dli_fname,
                libc::RTLD_LAZY | libc::RTLD_NOLOAD | libc::RTLD_NODELETE,
            )
            .is_null()
    }
}

/// Keeps the file that holds this code loaded until the process ends.
#[cfg(windows)]
pub(super) fn pin_library() -> bool {
    use windows_sys::Win32::System::LibraryLoader::{
        GetModuleHandleExW, GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS, GET_MODULE_HANDLE_EX_FLAG_PIN,
    };

    let own = pin_library as fn() -> bool as *const u16;
    let mut module = std::ptr::null_mut();
    let flags = GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN;
    // SAFETY: with `FROM_ADDRESS` the second argument is an address, not a text.
    unsafe { GetModuleHandleExW(flags, own, &mut module) != 0 }
}

#[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
pub(super) fn pin_library() -> bool {
    false
}

/// What `command` writes to its output, when it ends it within `limit`. The process is ended
/// after that, or once `cancel` is set.
#[cfg_attr(not(any(windows, test)), allow(dead_code))]
pub(super) fn output(mut command: Command, limit: Duration, cancel: &AtomicBool) -> Option<String> {
    let deadline = Instant::now() + limit;
    let mut child: Child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let pipe = child.stdout.take();
    let (done, report) = mpsc::channel();
    let reader = thread::Builder::new()
        .name("couch-host-report".into())
        .spawn(move || {
            let mut text = String::new();
            let read = pipe.map(|pipe| pipe.take(MAX_REPORT).read_to_string(&mut text));
            let _ = done.send(matches!(read, Some(Ok(_))).then_some(text));
        });
    let text = loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if reader.is_err() || left.is_zero() || cancel.load(Ordering::SeqCst) {
            break None;
        }
        match report.recv_timeout(left.min(LOOK)) {
            Ok(text) => break text,
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => break None,
        }
    };
    // It has ended already, unless it overran.
    let _ = child.kill();
    let _ = child.wait();
    if let Ok(reader) = reader {
        // The pipe closes with the process, unless another process that the game started just
        // then has inherited it. That thread is left, and the file that holds its code is kept.
        match report.recv_timeout(CLOSE) {
            Err(RecvTimeoutError::Timeout) => {
                pin_library();
            }
            Ok(_) | Err(RecvTimeoutError::Disconnected) => {
                let _ = reader.join();
            }
        }
    }
    text
}

#[cfg(windows)]
mod windows {
    use std::ffi::{OsStr, OsString};
    use std::mem::{size_of, zeroed};
    use std::os::windows::ffi::{OsStrExt, OsStringExt};
    use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
    use std::path::PathBuf;
    use std::sync::{Mutex, MutexGuard, PoisonError};
    use std::time::Duration;

    use super::Prompt;

    use windows_sys::Win32::Foundation::{
        GetLastError, ERROR_CANCELLED, ERROR_FILE_NOT_FOUND, ERROR_NO_MORE_ITEMS, ERROR_SUCCESS,
        WAIT_TIMEOUT,
    };
    use windows_sys::Win32::System::Com::{
        CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE,
    };
    use windows_sys::Win32::System::Registry::{
        RegCloseKey, RegEnumKeyExW, RegEnumValueW, RegOpenKeyExW, HKEY, HKEY_CURRENT_USER,
        HKEY_LOCAL_MACHINE, KEY_READ,
    };
    use windows_sys::Win32::System::SystemInformation::GetSystemDirectoryW;
    use windows_sys::Win32::System::Threading::WaitForSingleObject;
    use windows_sys::Win32::UI::Shell::{
        ShellExecuteExW, SEE_MASK_CLASSKEY, SEE_MASK_FLAG_NO_UI, SEE_MASK_NOASYNC,
        SEE_MASK_NOCLOSEPROCESS, SHELLEXECUTEINFOW,
    };
    use windows_sys::Win32::UI::WindowsAndMessaging::SW_HIDE;

    /// The elevated process of a change that has outlasted its wait.
    static LINGERING: Mutex<Option<OwnedHandle>> = Mutex::new(None);

    fn lingering() -> MutexGuard<'static, Option<OwnedHandle>> {
        LINGERING.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Whether that process still runs.
    pub(super) fn changing() -> bool {
        let mut kept = lingering();
        let runs = kept.as_ref().is_some_and(|process| {
            // SAFETY: the handle is open while it is kept.
            unsafe { WaitForSingleObject(process.as_raw_handle(), 0) == WAIT_TIMEOUT }
        });
        if !runs {
            *kept = None;
        }
        runs
    }

    /// The system's Windows PowerShell by its full path, and the system folder to run it in, so
    /// that nothing is loaded from the game's.
    pub(super) fn powershell() -> Option<(PathBuf, PathBuf)> {
        let mut buffer = [0u16; 260];
        // SAFETY: the buffer has the length that is passed.
        let length = unsafe { GetSystemDirectoryW(buffer.as_mut_ptr(), buffer.len() as u32) };
        let folder = PathBuf::from(OsString::from_wide(buffer.get(..length as usize)?));
        let program = folder.join(r"WindowsPowerShell\v1.0\powershell.exe");
        (length != 0).then_some((program, folder))
    }

    fn wide(text: impl AsRef<OsStr>) -> Vec<u16> {
        text.as_ref().encode_wide().chain([0]).collect()
    }

    /// A registry key that is open for reading.
    struct Key(HKEY);

    impl Key {
        /// The error is the system's.
        fn open(parent: HKEY, path: &str) -> Result<Self, u32> {
            let path = wide(path);
            let mut key: HKEY = std::ptr::null_mut();
            // SAFETY: the path is a text with its end, and the handle is this function's own.
            match unsafe { RegOpenKeyExW(parent, path.as_ptr(), 0, KEY_READ, &mut key) } {
                ERROR_SUCCESS => Ok(Self(key)),
                error => Err(error),
            }
        }

        /// The names of its values, or with `keys` of its subkeys.
        fn names(&self, keys: bool) -> Option<Vec<String>> {
            // The longest name of a value, with its end; that of a key is shorter.
            let mut name = vec![0u16; 16_384];
            let mut names = Vec::new();
            for index in 0.. {
                let mut length = name.len() as u32;
                let (buffer, none) = (name.as_mut_ptr(), std::ptr::null_mut());
                // SAFETY: the buffer has the length that is passed; the rest is not asked for.
                let status = unsafe {
                    if keys {
                        let reserved = std::ptr::null();
                        let time = std::ptr::null_mut();
                        RegEnumKeyExW(
                            self.0,
                            index,
                            buffer,
                            &mut length,
                            reserved,
                            none,
                            std::ptr::null_mut(),
                            time,
                        )
                    } else {
                        RegEnumValueW(
                            self.0,
                            index,
                            buffer,
                            &mut length,
                            std::ptr::null(),
                            std::ptr::null_mut(),
                            std::ptr::null_mut(),
                            std::ptr::null_mut(),
                        )
                    }
                };
                match status {
                    ERROR_SUCCESS => {
                        names.push(String::from_utf16_lossy(name.get(..length as usize)?));
                    }
                    ERROR_NO_MORE_ITEMS => break,
                    _ => return None,
                }
            }
            Some(names)
        }
    }

    impl Drop for Key {
        fn drop(&mut self) {
            // SAFETY: the handle is open and closed only here.
            unsafe { RegCloseKey(self.0) };
        }
    }

    /// The names of the values of a key, none without the key.
    fn values(parent: HKEY, path: &str) -> Option<Vec<String>> {
        match Key::open(parent, path) {
            Ok(key) => key.names(false),
            Err(ERROR_FILE_NOT_FOUND) => Some(Vec::new()),
            Err(_) => None,
        }
    }

    pub(super) fn user_framework() -> Option<Vec<String>> {
        values(HKEY_CURRENT_USER, r"Software\Microsoft\.NETFramework")
    }

    /// The names of the values of the user's `Environment` and `Volatile Environment` keys, and of
    /// the latter's one key for each session.
    pub(super) fn user_environment() -> Option<Vec<String>> {
        let mut names = values(HKEY_CURRENT_USER, "Environment")?;
        match Key::open(HKEY_CURRENT_USER, "Volatile Environment") {
            Ok(volatile) => {
                names.extend(volatile.names(false)?);
                for session in volatile.names(true)? {
                    names.extend(values(volatile.0, &session)?);
                }
            }
            Err(ERROR_FILE_NOT_FOUND) => {}
            Err(_) => return None,
        }
        Some(names)
    }

    /// Every failure of the start but a refusal shows in the reading that follows.
    pub(super) fn elevate(arguments: &str, wait: Duration) -> Prompt {
        let Some((program, folder)) = powershell() else {
            return Prompt::NotShown;
        };
        // The machine's own class of programs, for what `runas` starts: in the merged view the
        // user's entries come first, and could put another command there.
        let Ok(class) = Key::open(HKEY_LOCAL_MACHINE, r"Software\Classes\exefile") else {
            return Prompt::NotShown;
        };
        let (verb, program, arguments, folder) =
            (wide("runas"), wide(program), wide(arguments), wide(folder));
        // SAFETY: the texts live until the call returns, which with `NOASYNC` is when it is done
        // with them. The process's handle is owned once, and so closed once.
        unsafe {
            // The shell may need COM on the thread that asks it.
            let com = CoInitializeEx(
                std::ptr::null(),
                (COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE) as u32,
            );
            let mut info: SHELLEXECUTEINFOW = zeroed();
            info.cbSize = size_of::<SHELLEXECUTEINFOW>() as u32;
            info.fMask = SEE_MASK_NOCLOSEPROCESS
                | SEE_MASK_NOASYNC
                | SEE_MASK_FLAG_NO_UI
                | SEE_MASK_CLASSKEY;
            info.hkeyClass = class.0;
            info.lpVerb = verb.as_ptr();
            info.lpFile = program.as_ptr();
            info.lpParameters = arguments.as_ptr();
            info.lpDirectory = folder.as_ptr();
            info.nShow = SW_HIDE;
            // It returns once the player has answered.
            let started = ShellExecuteExW(&mut info) != 0;
            let refused = !started && GetLastError() == ERROR_CANCELLED;
            if started && !info.hProcess.is_null() {
                let process = OwnedHandle::from_raw_handle(info.hProcess);
                // This process cannot end an elevated one; it only stops waiting for it.
                if WaitForSingleObject(info.hProcess, wait.as_millis() as u32) == WAIT_TIMEOUT {
                    *lingering() = Some(process);
                }
            }
            if com >= 0 {
                CoUninitialize();
            }
            if refused {
                Prompt::Refused
            } else {
                Prompt::Answered
            }
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn shell(script: &str) -> Command {
        let mut command = Command::new("sh");
        command.args(["-c", script]);
        command
    }

    #[test]
    fn a_process_gives_its_output() {
        let limit = Duration::from_secs(30);
        let report = output(shell("echo report"), limit, &AtomicBool::new(false));
        assert_eq!(report.as_deref(), Some("report\n"));
    }

    #[test]
    fn a_process_that_overruns_is_ended_and_gives_nothing() {
        let start = Instant::now();
        // `exec`, so that the process that holds the pipe is the one that is ended.
        let limit = Duration::from_millis(200);
        let report = output(
            shell("echo half; exec sleep 60"),
            limit,
            &AtomicBool::new(false),
        );
        assert_eq!(report, None);
        assert!(start.elapsed() < Duration::from_secs(30));
    }

    #[test]
    fn a_pipe_that_another_process_holds_is_not_waited_for() {
        let start = Instant::now();
        // The inner `sleep` has the pipe after the shell has ended.
        let limit = Duration::from_millis(200);
        let report = output(
            shell("sleep 40 & echo report"),
            limit,
            &AtomicBool::new(false),
        );
        assert_eq!(report, None);
        assert!(start.elapsed() < Duration::from_secs(30));
    }

    #[test]
    fn a_cancelled_process_is_ended_at_once() {
        let start = Instant::now();
        let limit = Duration::from_secs(60);
        let report = output(shell("exec sleep 60"), limit, &AtomicBool::new(true));
        assert_eq!(report, None);
        assert!(start.elapsed() < Duration::from_secs(30));
    }
}
