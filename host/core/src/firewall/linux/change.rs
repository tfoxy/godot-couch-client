//! A short terminal alternative and the separate, source-restricted system change.
use super::super::Outcome;
use super::*;
use std::sync::Mutex;

fn ufw_command(address: Ipv4Addr, base: u16, extra: &[u16]) -> String {
    let range = match address.octets() {
        [10, ..] => RANGES[0],
        [172, 16..=31, ..] => RANGES[1],
        [192, 168, ..] => RANGES[2],
        _ => return String::new(),
    };
    let mut line = format!("sudo ufw allow from {range} to any port {base}");
    for chunk in extra.chunks(15) {
        let mut list = Vec::new();
        for run in chunk.chunk_by(|a, b| a.checked_add(1) == Some(*b)) {
            let first = run[0];
            list.push(if run.len() == 1 {
                first.to_string()
            } else {
                format!("{first}:{}", run[run.len() - 1])
            });
        }
        line += &format!(
            " && sudo ufw allow proto udp from {range} to any port {}",
            list.join(",")
        );
    }
    line
}

fn firewalld_command(zone: &str, base: u16, extra: &[u16]) -> String {
    let mut options = format!("--zone={zone} --add-port={base}/tcp --add-port={base}/udp");
    for port in extra {
        options += &format!(" --add-port={port}/udp");
    }
    let line = format!("sudo firewall-cmd {options}");
    let both = format!("{line} && {line} --permanent");
    if extra.is_empty() && both.len() > 200 {
        // Share the checked arguments for unusually long zone names. Keep the
        // positional parameters local to the subshell.
        format!(
            r#"(set -- {options} && sudo firewall-cmd "$@" && sudo firewall-cmd "$@" --permanent)"#
        )
    } else {
        both
    }
}

struct Confirmation {
    args: Vec<String>,
    stamp: Vec<u8>,
}
static CONFIRMED: Mutex<Option<Confirmation>> = Mutex::new(None);

pub(super) fn prepare(
    system: &dyn System,
    target: &Target,
    address: Ipv4Addr,
    location: &Location,
    report: &mut Report,
    zone: Option<&str>,
) -> Vec<String> {
    if report.system != "ufw" && zone.is_none() {
        return Vec::new();
    }
    let base = target.port();
    let mut extra = target.udp_ports.clone();
    extra.retain(|&n| n != base);
    extra.sort_unstable();
    extra.dedup();
    let mut args = vec!["allow-local-players".into(), report.system.into()];
    report.command = if let Some(zone) = zone {
        args.push(zone.into());
        firewalld_command(zone, base, &extra)
    } else {
        ufw_command(address, base, &extra)
    };
    args.push(base.to_string());
    args.extend(extra.iter().map(u16::to_string));
    if report.system == "ufw" {
        let mut saved = CONFIRMED.lock().unwrap_or_else(|err| err.into_inner());
        if let Some(previous) = saved.as_ref().filter(|previous| previous.args == args) {
            if system.stamp(location.etc()).as_ref() != Some(&previous.stamp) {
                *saved = None;
            } else {
                report.verdict = Verdict::Allowed;
            }
        }
    }
    args
}

pub(crate) fn change(
    system: &dyn System,
    target: &Target,
    network: Option<(Ipv4Addr, NonZeroU32)>,
) -> Outcome {
    let location = system.location();
    let deadline = Instant::now() + READ_LIMIT;
    let (mut report, args) = inspect(system, target, network, &AtomicBool::new(false), &location);
    let outcome = |report, result| Outcome {
        report: Some(report),
        result,
    };
    if report.verdict == Verdict::Managed {
        return outcome(report, "managed");
    }
    let Some(mut command) = location.command("/usr/bin/pkexec") else {
        return outcome(report, "no_prompt");
    };
    if args.is_empty() {
        // A missing firewall-cmd looks the same as a failed Steam launch. Check
        // the host route with a command independent of either firewall.
        if let Location::Steam(Some(_)) = location {
            let reachable = location.command("/usr/bin/true").and_then(|probe| {
                let left = deadline.checked_duration_since(Instant::now())?;
                system.output(probe, left, &AtomicBool::new(false))
            });
            if reachable.is_none() {
                return outcome(report, "no_prompt");
            }
        }
        return outcome(report, "unknown");
    }
    command
        .args(["--disable-internal-agent", "/bin/sh", "-s", "--"])
        .args(&args);
    let (code, text) = match system.prompt(command, include_str!("apply.sh").trim_end()) {
        Some((126, _)) => {
            return Outcome {
                report: None,
                result: "refused",
            }
        }
        Some((127, _)) | None => return outcome(report, "no_prompt"),
        Some(reply) => reply,
    };
    if matches!(location, Location::Steam(_)) && !text.starts_with("changing\n") && code != 0 {
        return outcome(report, "no_prompt");
    }
    let verdict = match text.strip_prefix("changing\nreading\n").map(str::trim) {
        Some("allowed") => Verdict::Allowed,
        Some("not_allowed") => Verdict::NotAllowed,
        Some("managed") => Verdict::Managed,
        _ => Verdict::Unknown,
    };
    if report.system == "ufw" {
        *CONFIRMED.lock().unwrap_or_else(|err| err.into_inner()) = if verdict == Verdict::Allowed {
            system
                .stamp(location.etc())
                .map(|stamp| Confirmation { stamp, args })
        } else {
            None
        };
    }
    report.verdict = verdict;
    let result = match verdict {
        Verdict::Allowed => "done",
        Verdict::NotAllowed => "not_fixed",
        Verdict::Managed => "managed",
        _ => "unknown",
    };
    outcome(report, result)
}
