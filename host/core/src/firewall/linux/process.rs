//! Start only the specified program, with only its explicit environment and stdio.
//! Use posix_spawn directly to stay within the library's glibc 2.34 symbol limit.
use std::ffi::CString;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::process::Command;
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

struct Actions(libc::posix_spawn_file_actions_t);

impl Drop for Actions {
    fn drop(&mut self) {
        // SAFETY: only constructed after a successful init.
        unsafe {
            libc::posix_spawn_file_actions_destroy(&mut self.0);
        }
    }
}

fn strings(items: &[CString]) -> Vec<*mut libc::c_char> {
    items
        .iter()
        .map(|s| s.as_ptr().cast_mut())
        .chain([ptr::null_mut()])
        .collect()
}

fn start(command: Command, script: &str) -> Option<(libc::pid_t, io::PipeReader)> {
    let args = std::iter::once(command.get_program())
        .chain(command.get_args())
        .map(|s| CString::new(s.as_encoded_bytes()))
        .collect::<Result<Vec<_>, _>>()
        .ok()?;
    let env = command
        .get_envs()
        .filter_map(|(k, v)| Some([k.as_encoded_bytes(), b"=", v?.as_encoded_bytes()].concat()))
        .map(CString::new)
        .collect::<Result<Vec<_>, _>>()
        .ok()?;
    // Fill and close the input before spawning. A refused prompt cannot break a
    // write in the game, and an undersized pipe cannot leave it waiting for a reader.
    let (input, mut sender) = io::pipe().ok()?;
    // SAFETY: sender is the open write end of this private pipe.
    if unsafe { libc::fcntl(sender.as_raw_fd(), libc::F_SETFL, libc::O_NONBLOCK) } != 0 {
        return None;
    }
    sender.write_all(script.as_bytes()).ok()?;
    drop(sender);
    let (read, write) = io::pipe().ok()?;
    let mut pid = 0;
    // SAFETY: the pipes, strings and null-terminated pointer arrays live through
    // spawn. No callbacks run after fork.
    unsafe {
        let mut actions = std::mem::MaybeUninit::uninit();
        if libc::posix_spawn_file_actions_init(actions.as_mut_ptr()) != 0 {
            return None;
        }
        let mut actions = Actions(actions.assume_init());
        let a = &mut actions.0;
        if libc::posix_spawn_file_actions_adddup2(a, input.as_raw_fd(), 0) != 0
            || libc::posix_spawn_file_actions_adddup2(a, write.as_raw_fd(), 1) != 0
            || libc::posix_spawn_file_actions_addopen(
                a,
                2,
                c"/dev/null".as_ptr(),
                libc::O_WRONLY,
                0,
            ) != 0
            || libc::posix_spawn_file_actions_addchdir_np(a, c"/".as_ptr()) != 0
            || libc::posix_spawn_file_actions_addclosefrom_np(a, 3) != 0
            || libc::posix_spawn(
                &mut pid,
                args[0].as_ptr(),
                a,
                ptr::null(),
                strings(&args).as_ptr(),
                strings(&env).as_ptr(),
            ) != 0
        {
            return None;
        }
        Some((pid, read))
    }
}

fn wait(pid: libc::pid_t, options: i32) -> Option<i32> {
    let mut status = 0;
    loop {
        // SAFETY: pid is a child of this process and status is writable.
        let result = unsafe { libc::waitpid(pid, &mut status, options) };
        if result == pid {
            return Some(status);
        }
        if result == 0 {
            return None;
        }
        if io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
            return Some(-1);
        }
    }
}

pub(super) fn output(command: Command, limit: Duration, cancel: &AtomicBool) -> Option<String> {
    let (code, text) = run(command, "", Some(Instant::now() + limit), cancel)?;
    // Boolean queries return 1 for "no". Unassigned interfaces can also have a nonzero status.
    (code == 0 || matches!(text.trim(), "no" | "no zone")).then_some(text)
}

static LINGERING: Mutex<Option<libc::pid_t>> = Mutex::new(None);

pub(crate) fn changing() -> bool {
    let mut kept = LINGERING.lock().unwrap_or_else(|e| e.into_inner());
    if kept.is_some_and(|pid| wait(pid, libc::WNOHANG).is_none()) {
        return true;
    }
    *kept = None;
    false
}

pub(super) fn prompt(command: Command, script: &str) -> Option<(i32, String)> {
    run(command, script, None, &AtomicBool::new(false))
}

// A prompt has no deadline. The script signals both transitions on stdout,
// so the password wait is never charged to the change or the closing reading.
fn run(
    command: Command,
    script: &str,
    mut deadline: Option<Instant>,
    cancel: &AtomicBool,
) -> Option<(i32, String)> {
    let elevated = deadline.is_none();
    let mut reading = false;
    let (pid, mut pipe) = start(command, script)?;
    let mut bytes = Vec::new();
    let mut buffer = [0; 8192];
    let mut fd = libc::pollfd {
        fd: pipe.as_raw_fd(),
        events: libc::POLLIN,
        revents: 0,
    };
    loop {
        let left = deadline.map_or(Duration::MAX, |t| {
            t.saturating_duration_since(Instant::now())
        });
        if left.is_zero() || cancel.load(Ordering::SeqCst) || bytes.len() > 1024 * 1024 {
            break;
        }
        // SAFETY: the pipe is open and this thread owns its only reader.
        let timeout = if deadline.is_none() && fd.fd >= 0 {
            -1
        } else {
            left.as_millis().clamp(1, 50) as i32
        };
        let ready = unsafe { libc::poll(&mut fd, 1, timeout) };
        if ready < 0 && io::Error::last_os_error().kind() != io::ErrorKind::Interrupted {
            break;
        }
        if ready <= 0 && fd.fd >= 0 {
            continue;
        }
        match if fd.fd < 0 {
            Ok(0)
        } else {
            pipe.read(&mut buffer)
        } {
            Ok(0) => {
                if let Some(status) = wait(pid, libc::WNOHANG) {
                    let code = if status >= 0 && libc::WIFEXITED(status) {
                        libc::WEXITSTATUS(status)
                    } else {
                        -1
                    };
                    return Some((code, String::from_utf8(bytes).ok()?));
                }
                fd.fd = -1;
            }
            Ok(n) => {
                bytes.extend_from_slice(&buffer[..n]);
                if elevated && deadline.is_none() {
                    deadline = Some(Instant::now() + super::super::CHANGE_WAIT);
                }
                if elevated && !reading && bytes.starts_with(b"changing\nreading\n") {
                    reading = true;
                    deadline = Some(Instant::now() + super::READ_LIMIT);
                }
            }
            Err(e) if e.kind() == io::ErrorKind::Interrupted => (),
            Err(_) => break,
        }
    }
    if elevated {
        *LINGERING.lock().unwrap_or_else(|e| e.into_inner()) = Some(pid);
        return Some((-1, "changing\n".into()));
    }
    if wait(pid, libc::WNOHANG).is_none() {
        // SAFETY: only the child started above can be ended here.
        unsafe {
            libc::kill(pid, libc::SIGKILL);
        }
        wait(pid, 0);
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_explicit_environment_and_arguments_reach_a_tool() {
        let mut command = Command::new("/usr/bin/env");
        command.env_clear().env("LC_ALL", "C");
        assert_eq!(
            output(command, Duration::from_secs(5), &AtomicBool::new(false)).as_deref(),
            Some("LC_ALL=C\n")
        );
    }
}
