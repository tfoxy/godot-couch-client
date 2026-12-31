//! Linux firewall selection and readings. Only the selected interface's runtime zone counts.

use std::ffi::CStr;
use std::io::Read;
use std::net::Ipv4Addr;
use std::num::NonZeroU32;
use std::path::Path;
use std::process::Command;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

mod change;
mod process;
pub(super) use change::change;
pub(super) use process::changing;

use super::{Native, Report, Target, Verdict, READ_LIMIT};

const FIREWALL: &str = "/usr/bin/firewall-cmd";
const LAUNCHER: &str = "/usr/bin/steam-runtime-launch-client";
const RANGES: [&str; 3] = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"];

/// Where to find the host's files and run its tools.
#[derive(Debug, PartialEq)]
pub enum Location {
    Local,
    Steam(Option<String>),
}

impl Location {
    fn detect(marker: bool, container: Option<&str>, bus: Option<String>) -> Self {
        if marker || container == Some("pressure-vessel") {
            Self::Steam(bus.filter(|name| !name.is_empty()))
        } else {
            Self::Local
        }
    }

    fn etc(&self) -> &'static str {
        match self {
            Self::Local => "/etc",
            Self::Steam(_) => "/run/host/etc",
        }
    }

    fn command(&self, program: &str) -> Option<Command> {
        let mut command = match self {
            Self::Local => Command::new(program),
            Self::Steam(Some(bus)) => {
                let mut launch = Command::new(LAUNCHER);
                launch.args([&format!("--bus-name={bus}"), "--", program]);
                launch
            }
            Self::Steam(None) => return None,
        };
        command
            .env_clear()
            .current_dir("/")
            .env("LC_ALL", "C")
            .env("PATH", "/usr/sbin:/usr/bin:/sbin:/bin");
        if matches!(self, Self::Steam(_)) {
            for key in ["DBUS_SESSION_BUS_ADDRESS", "XDG_RUNTIME_DIR"] {
                if let Some(value) = std::env::var_os(key) {
                    command.env(key, value);
                }
            }
        }
        Some(command)
    }
}

/// The small part of the host that a reading needs. Tests supply recorded answers.
pub trait System {
    fn location(&self) -> Location;
    fn prompt(&self, command: Command, script: &str) -> Option<(i32, String)>;
    fn stamp(&self, etc: &str) -> Option<Vec<u8>>;
    fn interface(&self, index: NonZeroU32) -> Option<String>;
    fn text(&self, path: &str) -> Option<String>;
    fn output(&self, command: Command, limit: Duration, cancel: &AtomicBool) -> Option<String>;
}

impl System for Native {
    fn prompt(&self, command: Command, script: &str) -> Option<(i32, String)> {
        process::prompt(command, script)
    }

    fn stamp(&self, etc: &str) -> Option<Vec<u8>> {
        use sha2::{Digest, Sha256};
        use std::os::unix::fs::MetadataExt;
        // ufw's rule files need not be readable to stat them. Include the directories
        // themselves so replacement, addition and deletion invalidate the confirmation.
        let mut hash = Sha256::new();
        let mut paths = vec![format!("{etc}/default/ufw").into()];
        for folder in ["ufw", "ufw/applications.d"] {
            let dir = Path::new(etc).join(folder);
            for entry in std::fs::read_dir(&dir).ok()? {
                paths.push(entry.ok()?.path());
            }
            paths.push(dir);
        }
        paths.sort();
        for path in paths {
            let info = path.metadata().ok()?;
            hash.update(path.as_os_str().as_encoded_bytes());
            hash.update(info.ino().to_ne_bytes());
            hash.update(info.ctime().to_ne_bytes());
            hash.update(info.ctime_nsec().to_ne_bytes());
        }
        Some(hash.finalize().to_vec())
    }

    fn location(&self) -> Location {
        Location::detect(
            Path::new("/run/pressure-vessel").exists(),
            std::env::var("container").ok().as_deref(),
            std::env::var("SRT_LAUNCHER_SERVICE_ALONGSIDE_STEAM").ok(),
        )
    }

    fn interface(&self, index: NonZeroU32) -> Option<String> {
        let mut name = [0; libc::IF_NAMESIZE];
        // SAFETY: if_indextoname fills this IF_NAMESIZE buffer with a terminated name on success.
        unsafe {
            let result = libc::if_indextoname(index.get(), name.as_mut_ptr());
            if result.is_null() {
                return None;
            }
            Some(CStr::from_ptr(result).to_str().ok()?.to_owned())
        }
    }

    fn text(&self, path: &str) -> Option<String> {
        let mut text = String::new();
        let file = std::fs::File::open(path).ok()?;
        let size = file.take(65537).read_to_string(&mut text).ok()?;
        (size <= 65536).then_some(text)
    }

    fn output(&self, command: Command, limit: Duration, cancel: &AtomicBool) -> Option<String> {
        process::output(command, limit, cancel)
    }
}

/// Read one literal assignment. Never source firewall configuration as shell code.
fn setting<'a>(text: &'a str, key: &str) -> Option<&'a str> {
    let mut values = text.lines().filter_map(|line| {
        let (name, value) = line.split('#').next()?.split_once('=')?;
        (name.trim() == key).then_some(value.trim())
    });
    let value = values.next()?;
    if values.next().is_some() {
        return None;
    }
    for quote in ['"', '\''] {
        if let Some(inner) = value.strip_prefix(quote) {
            return inner.strip_suffix(quote);
        }
    }
    Some(value)
}

fn valid_zone(zone: &str) -> bool {
    (1..=64).contains(&zone.len())
        && zone
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
}

fn ufw(system: &dyn System, etc: &str) -> Report {
    let conf = system.text(&format!("{etc}/ufw/ufw.conf"));
    let defaults = system.text(&format!("{etc}/default/ufw"));
    let enabled = conf.as_deref().and_then(|text| setting(text, "ENABLED"));
    let policy = defaults
        .as_deref()
        .and_then(|text| setting(text, "DEFAULT_INPUT_POLICY"));
    if enabled.is_some_and(|v| v.eq_ignore_ascii_case("yes"))
        && matches!(policy, Some("DROP" | "REJECT"))
    {
        Report {
            system: "ufw",
            verdict: Verdict::Suspected,
            ..Report::UNKNOWN
        }
    } else {
        Report::UNKNOWN
    }
}

fn ports(target: &Target) -> impl Iterator<Item = (u16, &'static str)> + '_ {
    [(target.port(), "tcp"), (target.port(), "udp")]
        .into_iter()
        .chain(target.udp_ports.iter().map(|&port| (port, "udp")))
}

fn coverage(list: &str, target: &Target) -> Option<Verdict> {
    let mut policy = None;
    let mut open = None;
    let mut rules = std::collections::HashSet::new();
    for line in list.lines().map(str::trim) {
        if let Some(value) = line.strip_prefix("target:") {
            policy = Some(value.trim());
        } else if let Some(value) = line.strip_prefix("ports:") {
            open = Some(value);
        } else if line.starts_with("rule ") {
            rules.insert(line);
        }
    }
    match policy? {
        "ACCEPT" => return Some(Verdict::Allowed),
        "default" | "DROP" | "REJECT" | "%%REJECT%%" => (),
        _ => return None,
    }
    let open = open?;
    let covered = ports(target).all(|(port, proto)| {
        open.split_ascii_whitespace().any(|entry| {
            entry.split_once('/').is_some_and(|(range, p)| p == proto && super::includes(range, port))
        }) || RANGES.iter().all(|source| {
            let rule = format!(
                r#"rule family="ipv4" source address="{source}" port port="{port}" protocol="{proto}" accept"#
            );
            rules.contains(rule.as_str())
        })
    });
    Some(if covered {
        Verdict::Allowed
    } else {
        Verdict::NotAllowed
    })
}

struct Query<'a> {
    system: &'a dyn System,
    location: &'a Location,
    deadline: Instant,
    cancel: &'a AtomicBool,
}

impl Query<'_> {
    fn run(&self, args: &[&str]) -> Option<String> {
        let mut command = self.location.command(FIREWALL)?;
        command.args(args);
        let left = self.deadline.checked_duration_since(Instant::now())?;
        if self.cancel.load(Ordering::SeqCst) {
            return None;
        }
        self.system
            .output(command, left, self.cancel)
            .map(|s| s.trim().to_owned())
    }

    fn firewalld(&self, target: &Target, index: NonZeroU32) -> Option<(Verdict, Option<String>)> {
        match self.run(&["--query-panic"])?.as_str() {
            "yes" => return Some((Verdict::Managed, None)),
            "no" => (),
            _ => return None,
        }
        // New versions no longer implement lockdown.
        let help = self.run(&["--help"])?;
        if !help.contains("--query-panic") {
            return None;
        }
        if help.contains("--query-lockdown") {
            match self.run(&["--query-lockdown"])?.as_str() {
                "yes" => return Some((Verdict::Managed, None)),
                "no" => (),
                _ => return None,
            }
        }
        let name = self.system.interface(index)?;
        let mut zone = self.run(&[&format!("--get-zone-of-interface={name}")])?;
        if zone == "no zone" {
            zone = self.run(&["--get-default-zone"])?;
        }
        if !valid_zone(&zone) {
            return None;
        }
        let verdict = self
            .run(&[&format!("--zone={zone}"), "--list-all"])
            .and_then(|list| coverage(&list, target))
            .unwrap_or(Verdict::Unknown);
        Some((verdict, Some(zone)))
    }
}

pub(super) fn read(
    system: &dyn System,
    target: &Target,
    network: Option<(Ipv4Addr, NonZeroU32)>,
    cancel: &AtomicBool,
) -> Report {
    inspect(system, target, network, cancel, &system.location()).0
}

fn inspect(
    system: &dyn System,
    target: &Target,
    network: Option<(Ipv4Addr, NonZeroU32)>,
    cancel: &AtomicBool,
    location: &Location,
) -> (Report, Vec<String>) {
    let Some((address, index)) = network else {
        return (Report::UNKNOWN, Vec::new());
    };
    let query = Query {
        system,
        location,
        deadline: Instant::now() + READ_LIMIT,
        cancel,
    };
    let (mut report, zone) = if query.run(&["--state"]).as_deref() == Some("running") {
        let (verdict, zone) = query
            .firewalld(target, index)
            .unwrap_or((Verdict::Unknown, None));
        (
            Report {
                system: "firewalld",
                verdict,
                ..Report::UNKNOWN
            },
            zone,
        )
    } else if !cancel.load(Ordering::SeqCst) && Instant::now() < query.deadline {
        (ufw(system, query.location.etc()), None)
    } else {
        return (Report::UNKNOWN, Vec::new());
    };
    let args = change::prepare(
        system,
        target,
        address,
        location,
        &mut report,
        zone.as_deref(),
    );
    (report, args)
}

#[cfg(test)]
mod script;
#[cfg(test)]
pub(crate) mod tests;
