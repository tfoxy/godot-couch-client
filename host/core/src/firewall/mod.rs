//! Whether the firewall lets players reach a game, and the change that lets them in.
//!
//! On Windows a query script reports the firewall as facts in JSON, and [`report`] reads them. The change is
//! a second script, run elevated after the Windows prompt, which makes its own reading and its own
//! choice of rules: an elevated process takes nothing from its parent but the game's path, port,
//! name and interface index. [`System`] runs both, so that the rules here can be checked without Windows.

use std::net::Ipv4Addr;
use std::num::{NonZeroU16, NonZeroU32};
use std::sync::atomic::AtomicBool;
use std::time::Duration;

use serde_json::Value;

#[cfg(test)]
mod change;
pub(crate) mod job;
#[cfg(target_os = "linux")]
pub mod linux;
pub mod script;
mod system;

pub use system::Native;

/// How long the change may run after the player has answered the prompt. A slow PC right after a
/// restart needs more than 15 seconds.
pub const CHANGE_WAIT: Duration = Duration::from_secs(45);
/// How long a reading may take; its process is ended then.
pub const READ_LIMIT: Duration = Duration::from_secs(30);
/// The most characters of the game's name in the name of a rule.
const MAX_TITLE: usize = 64;

/// The game that the firewall is asked about.
#[derive(Debug, Clone, PartialEq)]
pub struct Target {
    path: String,
    port: NonZeroU16,
    pub(crate) udp_ports: Vec<u16>,
    title: String,
}

impl Target {
    /// `path` is the full path of the game's program. A Windows rule writes it with backslashes,
    /// while an engine may give it with slashes. `name` is cut to what a rule's name takes, which
    /// has no `|`.
    pub fn new(path: &str, port: NonZeroU16, name: &str) -> Self {
        let bytes = path.as_bytes();
        let windows = path.starts_with("\\\\")
            || path.starts_with("//") && cfg!(windows)
            || bytes.first().is_some_and(u8::is_ascii_alphabetic) && bytes.get(1) == Some(&b':');
        Self {
            path: if windows {
                path.replace('/', "\\")
            } else {
                path.to_owned()
            },
            port,
            udp_ports: Vec::new(),
            title: name
                .chars()
                .filter(|&c| !c.is_control() && c != '|')
                .take(MAX_TITLE)
                .collect(),
        }
    }

    pub fn path(&self) -> &str {
        &self.path
    }

    pub fn port(&self) -> u16 {
        self.port.get()
    }

    pub fn title(&self) -> &str {
        &self.title
    }

    /// Whether a rule can name this program. Windows expands `%` variables in a rule's program,
    /// so such a path would give a rule for another one, and no Windows path has the other
    /// characters, but for the `?` of the long path prefix.
    fn nameable(&self) -> bool {
        let rest = self.path.strip_prefix(r"\\?\").unwrap_or(&self.path);
        !rest
            .chars()
            .any(|c| c.is_control() || r#"%"<>|*?"#.contains(c))
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub enum Verdict {
    #[default]
    Unknown,
    Suspected,
    Managed,
    Blocked,
    NotAllowed,
    Allowed,
}

impl Verdict {
    pub fn name(self) -> &'static str {
        match self {
            Self::Unknown => "unknown",
            Self::Suspected => "suspected",
            Self::Managed => "managed",
            Self::Blocked => "blocked",
            Self::NotAllowed => "not_allowed",
            Self::Allowed => "allowed",
        }
    }
}

/// The verdict and the details from the same reading. Only the names needed for the report
/// survive the reading.
#[derive(Debug, PartialEq)]
pub struct Report {
    pub verdict: Verdict,
    pub system: &'static str,
    pub command: String,
    blocking: Vec<String>,
    allowed: u8,
    networks: u8,
}

impl Report {
    const UNKNOWN: Self = Self {
        verdict: Verdict::Unknown,
        system: "",
        command: String::new(),
        blocking: Vec::new(),
        allowed: 0,
        networks: 0,
    };
}

/// What a change came to.
#[derive(Debug, PartialEq)]
pub struct Outcome {
    /// The reading after the change, and `None` when there was none.
    pub report: Option<Report>,
    /// `done`, `refused`, `no_prompt`, `not_fixed`, `managed` or `unknown`.
    pub result: &'static str,
}

/// How the Windows prompt went.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Prompt {
    /// The player refused it.
    Refused,
    /// It could not be shown safely, so nothing was started.
    NotShown,
    /// It was answered, or the start failed in a way that the next reading shows.
    Answered,
}

/// The parts of the system that read and change the firewall.
pub trait System: Send + Sync {
    #[cfg(target_os = "linux")]
    fn linux(&self) -> Option<&dyn linux::System> {
        None
    }

    /// Whether this system has the firewall that the library reads.
    fn supported(&self) -> bool {
        true
    }

    /// Reads the offered address and its interface index when a request starts.
    fn network(&self, host: &str) -> Option<(Ipv4Addr, NonZeroU32)> {
        crate::address::players_network(&crate::os::adapters().ok()?, host)
    }

    /// Runs a query script without elevation and gives the JSON it reports. Its process is ended
    /// after `limit`, or once `cancel` is set, and then there is nothing.
    fn query(&self, script: &str, limit: Duration, cancel: &AtomicBool) -> Option<String>;

    /// Shows the Windows prompt, runs a script elevated and waits at most `wait` for it after the
    /// prompt.
    fn elevate(&self, script: &str, wait: Duration) -> Prompt;

    /// The names of the environment variables that the user's own registry gives a new process,
    /// an elevated one too. `None` when they cannot be read.
    fn user_environment(&self) -> Option<Vec<String>>;

    /// The names of the values of the user's .NET Framework key, where .NET also looks for some
    /// of what it takes from variables. None without the key, and `None` when it cannot be read.
    fn user_framework(&self) -> Option<Vec<String>>;

    /// Whether the elevated process of an earlier change still runs, as far as its handle tells.
    fn changing(&self) -> bool {
        false
    }

    /// Keeps the library's own file in memory until the process ends, so that unloading it is
    /// safe while a change waits for the prompt. `false` when it could not.
    fn pin(&self) -> bool {
        system::pin_library()
    }
}

/// A new reading of the firewall, never a kept one.
pub fn read(
    system: &dyn System,
    target: &Target,
    network: Option<(Ipv4Addr, NonZeroU32)>,
    cancel: &AtomicBool,
) -> Report {
    #[cfg(target_os = "linux")]
    if let Some(linux) = system.linux() {
        return linux::read(linux, target, network, cancel);
    }
    let Some((_, index)) = network else {
        return Report::UNKNOWN;
    };
    if !target.nameable() {
        return Report::UNKNOWN;
    }
    system
        .query(&script::query(target, index), READ_LIMIT, cancel)
        .map_or(Report::UNKNOWN, |facts| report(&facts, target))
}

/// The beginnings of the variables with which .NET, and so Windows PowerShell, loads a library
/// that they name before it runs anything.
const LOADERS: [&str; 3] = ["COR_", "COMPLUS_", "APPDOMAIN_MANAGER_"];
/// The variables that name the Windows folder, under which the system's libraries are found.
const FOLDERS: [&str; 2] = ["windir", "SystemRoot"];
/// The values of the .NET Framework key that stand for `COMPLUS_` variables.
const SETTINGS: [&str; 2] = ["Version", "InstallRoot"];

fn starts(name: &str, start: &str) -> bool {
    let head = name.as_bytes().get(..start.len());
    head.is_some_and(|head| head.eq_ignore_ascii_case(start.as_bytes()))
}

fn is_one_of(name: &str, names: &[&str]) -> bool {
    names.iter().any(|one| name.eq_ignore_ascii_case(one))
}

/// Whether a user's variable could bring a library into the elevated process.
fn unsafe_variable(name: &str) -> bool {
    LOADERS.iter().any(|start| starts(name, start)) || is_one_of(name, &FOLDERS)
}

/// The same for a value of the user's .NET Framework key.
fn unsafe_setting(name: &str) -> bool {
    starts(name, "COR_") || is_one_of(name, &SETTINGS)
}

/// Asks to change the firewall. The result comes from a new reading, never from how the elevated
/// process ended. No prompt is shown without an interface index, for a program that no rule can
/// name, or while the user's variables or .NET Framework key could load a library into the
/// elevated process or cannot be read.
pub fn change(
    system: &dyn System,
    target: &Target,
    network: Option<(Ipv4Addr, NonZeroU32)>,
) -> Outcome {
    #[cfg(target_os = "linux")]
    if let Some(linux) = system.linux() {
        return linux::change(linux, target, network);
    }
    let unasked = |report, result| Outcome { report, result };
    let Some((_, index)) = network else {
        return unasked(Some(Report::UNKNOWN), "unknown");
    };
    if !target.nameable() {
        return unasked(Some(Report::UNKNOWN), "unknown");
    }
    let none = |names: Option<Vec<String>>, refused: fn(&str) -> bool| {
        names.is_some_and(|names| !names.iter().any(|name| refused(name)))
    };
    let safe = none(system.user_environment(), unsafe_variable)
        && none(system.user_framework(), unsafe_setting);
    if !safe {
        return unasked(None, "unknown");
    }
    match system.elevate(&script::fix(target, index), CHANGE_WAIT) {
        Prompt::Refused => return unasked(None, "refused"),
        Prompt::NotShown => return unasked(None, "unknown"),
        Prompt::Answered => {}
    }
    let report = read(system, target, network, &AtomicBool::new(false));
    Outcome {
        result: match report.verdict {
            Verdict::Allowed => "done",
            Verdict::Blocked | Verdict::NotAllowed => "not_fixed",
            Verdict::Managed => "managed",
            Verdict::Unknown | Verdict::Suspected => "unknown",
        },
        report: Some(report),
    }
}

/// The verdict on the facts that a query reported: `Unknown` when they cannot be read.
fn report(facts: &str, target: &Target) -> Report {
    serde_json::from_str(facts)
        .ok()
        .filter(|_| target.nameable())
        .and_then(|facts| Facts::parse(&facts))
        .map_or(Report::UNKNOWN, |facts| facts.report(target))
}

/// The firewall's profiles, as bits.
const PROFILES: [&str; 3] = ["domain", "private", "public"];

fn profile_bit(name: &str) -> u8 {
    PROFILES
        .iter()
        .position(|profile| profile.eq_ignore_ascii_case(name))
        .map_or(0, |at| 1 << at)
}

/// The profiles of a rule, written as `Any` or as a list such as `Domain, Private`.
fn profile_bits(text: &str) -> u8 {
    if text.eq_ignore_ascii_case("Any") {
        return 0b111;
    }
    text.split(',')
        .fold(0, |bits, name| bits | profile_bit(name.trim()))
}

struct Rule {
    /// The change in the tests names rules by it; here it only has to be readable.
    #[cfg_attr(not(test), allow(dead_code))]
    name: String,
    display_name: String,
    program: String,
    inbound: bool,
    enabled: bool,
    block: bool,
    allow: bool,
    profiles: u8,
    /// Made on this PC, not by policy.
    local: bool,
    protocol: String,
    ports: Vec<String>,
    remote: Vec<String>,
    /// It has a further condition: an interface, a service, a user and so on.
    limited: bool,
}

impl Rule {
    fn parse(rule: &Value) -> Option<Self> {
        // A value that is missing comes as an empty text, which must not pass for one that says
        // that the rule does not count.
        let text = |name: &str| {
            let text = rule.get(name)?.as_str()?;
            (!text.is_empty()).then(|| text.to_owned())
        };
        // Whether a member that has one of two values has the first.
        let first = |name: &str, one: &str, other: &str| {
            let text = text(name)?;
            (text == one || text == other).then(|| text == one)
        };
        let block = first("action", "Block", "Allow")?;
        let profiles = text("profiles")?;
        let known = |name: &str| profile_bit(name.trim()) != 0;
        if !profiles.eq_ignore_ascii_case("Any") && !profiles.split(',').all(known) {
            return None;
        }
        let rule = Self {
            name: text("name")?,
            display_name: text("displayName").unwrap_or_default(),
            program: text("program")?,
            inbound: first("direction", "Inbound", "Outbound")?,
            enabled: first("enabled", "True", "False")?,
            block,
            allow: !block,
            profiles: profile_bits(&profiles),
            local: text("source")? == "Local",
            protocol: text("protocol")?,
            ports: texts(rule.get("localPorts")?)?,
            remote: texts(rule.get("remoteAddresses")?)?,
            limited: !texts(rule.get("limits")?)?.is_empty(),
        };
        // Whether a rule about the game's protocols counts depends on its ports and addresses.
        let given =
            |list: &[String]| !list.is_empty() && list.iter().all(|entry| !entry.is_empty());
        let relevant = rule.covers("TCP") || rule.covers("UDP");
        (!relevant || given(&rule.ports) && given(&rule.remote)).then_some(rule)
    }

    /// Whether the rule is in force for this program and covers the game's traffic.
    fn counts(&self, target: &Target) -> bool {
        self.inbound
            && self.enabled
            && same_path(&self.program, &target.path)
            && (self.covers("TCP") || self.covers("UDP"))
            && self
                .ports
                .iter()
                .any(|entry| includes(entry, target.port()))
            && self.remote.iter().any(|address| {
                ["Any", "LocalSubnet", "LocalSubnet4"]
                    .iter()
                    .any(|wide| address.eq_ignore_ascii_case(wide))
            })
            && !self.limited
    }

    /// Whether the rule is about `protocol`, `TCP` or `UDP`.
    fn covers(&self, protocol: &str) -> bool {
        let number = if protocol == "TCP" { "6" } else { "17" };
        [protocol, number, "Any"]
            .iter()
            .any(|name| self.protocol.eq_ignore_ascii_case(name))
    }
}

/// Compares as .NET's `OrdinalIgnoreCase` does, and so as the scripts do: each character by its
/// single upper case, whatever stands beside it.
fn same_path(one: &str, other: &str) -> bool {
    one.chars().map(upper).eq(other.chars().map(upper))
}

/// A character without a single upper case of its own stays as it is, and so does one whose upper
/// case is ASCII while it is not.
fn upper(character: char) -> char {
    let mut upper = character.to_uppercase();
    match (upper.next(), upper.next()) {
        (Some(upper), None) if character.is_ascii() || !upper.is_ascii() => upper,
        _ => character,
    }
}

/// Whether an entry of a rule's local ports, `Any`, `80` or `8000-8080`, includes `port`.
fn includes(entry: &str, port: u16) -> bool {
    let (low, high) = entry.split_once('-').unwrap_or((entry, entry));
    entry.eq_ignore_ascii_case("Any")
        || matches!(
            (low.parse::<u16>(), high.parse::<u16>()),
            (Ok(low), Ok(high)) if (low..=high).contains(&port)
        )
}

/// A list of texts. PowerShell may write a list of one as the text alone.
fn texts(value: &Value) -> Option<Vec<String>> {
    match value {
        Value::String(text) => Some(vec![text.clone()]),
        _ => value
            .as_array()?
            .iter()
            .map(|text| text.as_str().map(str::to_owned))
            .collect(),
    }
}

/// A list of objects, or the one object alone.
fn objects(value: &Value) -> Option<Vec<&Value>> {
    match value {
        Value::Object(_) => Some(vec![value]),
        _ => Some(value.as_array()?.iter().collect()),
    }
}

/// What a query reports, as the reading takes it. The profiles are bits.
struct Facts {
    /// The profile of the selected network, as given by the query.
    active: u8,
    /// The profiles whose firewall is on.
    on: u8,
    /// The profiles on which policy ignores local rules or blocks all incoming connections.
    closed: u8,
    rules: Vec<Rule>,
}

impl Facts {
    /// `None` when something that the verdict needs is missing.
    fn parse(facts: &Value) -> Option<Self> {
        // Every Windows has rules for programs: none at all means that they could not be read.
        if facts.get("filters")?.as_u64()? == 0 {
            return None;
        }
        let mut active = 0;
        for category in texts(facts.get("networks")?)? {
            let bit = match category.as_str() {
                "DomainAuthenticated" => profile_bit("Domain"),
                category => profile_bit(category),
            };
            if bit == 0 {
                return None;
            }
            active |= bit;
        }
        let (mut known, mut on, mut closed) = (0, 0, 0);
        for profile in objects(facts.get("profiles")?)? {
            let text = |name: &str| profile.get(name)?.as_str();
            let bit = profile_bit(text("name")?);
            known |= bit;
            match text("enabled")? {
                "True" => on |= bit,
                "False" => {}
                _ => return None,
            }
            for setting in ["allowInbound", "allowLocalRules"] {
                match text(setting)? {
                    "False" => closed |= bit,
                    "True" | "NotConfigured" => {}
                    _ => return None,
                }
            }
        }
        if active & !known != 0 {
            return None;
        }
        Some(Self {
            active,
            on,
            closed,
            rules: objects(facts.get("rules")?)?
                .into_iter()
                .map(Rule::parse)
                .collect::<Option<_>>()?,
        })
    }

    fn report(&self, target: &Target) -> Report {
        if self.active == 0 {
            return Report::UNKNOWN;
        }
        // Report Allow coverage even on profiles the PC is not using.
        let allows = |protocol| {
            self.rules
                .iter()
                .filter(|rule| rule.allow && rule.covers(protocol) && rule.counts(target))
                .fold(0, |bits, rule| bits | rule.profiles)
        };
        let allowed = allows("TCP") & allows("UDP");

        // Only a Block on an active profile with its firewall on can decide the verdict.
        let on = self.active & self.on;
        let blocks = || {
            self.rules
                .iter()
                .filter(|rule| rule.block && rule.profiles & on != 0 && rule.counts(target))
        };
        let verdict = if self.closed & on != 0 || blocks().any(|rule| !rule.local) {
            Verdict::Managed
        } else if blocks().next().is_some() {
            Verdict::Blocked
        } else if allowed & on != on {
            Verdict::NotAllowed
        } else {
            Verdict::Allowed
        };
        let blocking = blocks()
            .filter(|rule| verdict == Verdict::Blocked || !rule.local)
            .filter(|rule| !rule.display_name.is_empty())
            .take(4)
            .map(|rule| {
                rule.display_name
                    .chars()
                    .take(128)
                    .map(|c| if c.is_control() { ' ' } else { c })
                    .collect()
            })
            .collect();
        Report {
            verdict,
            blocking,
            allowed,
            networks: self.active,
            system: "windows",
            command: String::new(),
        }
    }
}

#[cfg(test)]
mod tests;
