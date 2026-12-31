use super::*;
use std::collections::HashMap;
use std::num::NonZeroU16;

const NETWORK: Option<(Ipv4Addr, NonZeroU32)> =
    Some((Ipv4Addr::new(192, 168, 1, 2), NonZeroU32::new(19).unwrap()));

struct Recorded {
    files: HashMap<String, String>,
    replies: HashMap<String, String>,
    answer: Option<(i32, String)>,
    stamp: Option<Vec<u8>>,
    steam: bool,
    bus: Option<String>,
}

pub(super) fn target() -> Target {
    let mut game = Target::new("/games/one", NonZeroU16::new(13337).unwrap(), "ignored");
    game.udp_ports = vec![13337, 13338, 13338];
    game
}

impl Recorded {
    fn new() -> Self {
        Self {
            files: HashMap::from([
                (
                    "/etc/ufw/ufw.conf".into(),
                    "# example\nENABLED=yes\n".into(),
                ),
                (
                    "/etc/default/ufw".into(),
                    "DEFAULT_INPUT_POLICY=\"DROP\" # default".into(),
                ),
            ]),
            replies: HashMap::new(),
            answer: None,
            stamp: None,
            steam: false,
            bus: None,
        }
    }

    fn running(zone: &str) -> Self {
        let mut host = Self::new();
        let list =
            "home (active)\n  target: default\n  ports: 13337/tcp 13330-13338/udp\n  rich rules:\n";
        for (args, text) in [
            ("--state", "running\n"),
            ("--query-panic", "no"),
            ("--help", "--query-panic --query-lockdown"),
            ("--query-lockdown", "no"),
            ("--get-zone-of-interface=wlan0", zone),
            ("--zone=home --list-all", list),
        ] {
            host.replies.insert(args.into(), text.into());
        }
        host
    }

    fn check(&self, name: &str, verdict: Verdict) {
        let report = read(self, &target(), NETWORK, &AtomicBool::new(false));
        assert_eq!((report.system, report.verdict), (name, verdict));
    }
}

impl System for Recorded {
    fn prompt(&self, command: Command, script: &str) -> Option<(i32, String)> {
        let args = command
            .get_args()
            .map(|a| a.to_str().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(command.get_program(), "/usr/bin/pkexec");
        assert_eq!(script, include_str!("apply.sh").trim_end());
        assert_eq!(
            &args[..5],
            &[
                "--disable-internal-agent",
                "/bin/sh",
                "-s",
                "--",
                "allow-local-players"
            ]
        );
        if self.replies.contains_key("--state") {
            assert_eq!(&args[5..], &["firewalld", "home", "13337", "13338"]);
        } else {
            assert_eq!(&args[5..], &["ufw", "13337", "13338", "15555"]);
        }
        self.answer.clone()
    }
    fn stamp(&self, _: &str) -> Option<Vec<u8>> {
        self.stamp.clone()
    }

    fn location(&self) -> Location {
        Location::detect(self.steam, None, self.bus.clone())
    }
    fn interface(&self, index: NonZeroU32) -> Option<String> {
        assert_eq!(index.get(), 19);
        Some("wlan0".into())
    }
    fn text(&self, path: &str) -> Option<String> {
        self.files.get(path).cloned()
    }
    fn output(&self, command: Command, limit: Duration, _: &AtomicBool) -> Option<String> {
        assert!(limit <= READ_LIMIT);
        assert!(command
            .get_envs()
            .all(|(k, _)| !k.to_string_lossy().starts_with("LD_")));
        let mut args = command.get_args();
        if self.steam {
            assert_eq!(command.get_program(), LAUNCHER);
            let bus = self.bus.as_ref().unwrap();
            assert_eq!(args.next().unwrap(), format!("--bus-name={bus}").as_str());
            assert_eq!(args.next().unwrap(), "--");
            let program = args.next().unwrap();
            if program == "/usr/bin/true" {
                assert!(args.next().is_none());
                return self.replies.get("/usr/bin/true").cloned();
            }
            assert_eq!(program, FIREWALL);
        } else {
            assert_eq!(command.get_program(), FIREWALL);
        }
        let key = args
            .map(|s| s.to_str().unwrap())
            .collect::<Vec<_>>()
            .join(" ");
        self.replies.get(&key).cloned()
    }
}

pub(crate) fn check_zone(index: NonZeroU32) {
    let host = Recorded::running("home");
    let report = read(
        &host,
        &target(),
        Some((Ipv4Addr::LOCALHOST, index)),
        &AtomicBool::new(false),
    );
    assert_eq!(report.verdict, Verdict::Allowed);
}

#[test]
fn unelevated_ufw_never_assumes_a_rule_exists() {
    let mut host = Recorded::new();
    host.check("ufw", Verdict::Suspected);
    for rules in ["", "DENY IN Anywhere", "ALLOW IN Anywhere"] {
        host.files
            .insert("/etc/ufw/user.rules".into(), rules.into());
        host.check("ufw", Verdict::Suspected);
    }
    for conf in [
        "ENABLED=no",
        "ENABLED=yes\nENABLED=no",
        "ENABLED=$(whoami)",
        "ENABLED=yes; echo BAD",
    ] {
        host.files.insert("/etc/ufw/ufw.conf".into(), conf.into());
        host.check("", Verdict::Unknown);
    }
    host.files
        .insert("/etc/ufw/ufw.conf".into(), "ENABLED='yes'".into());
    for policy in ["ACCEPT", "DROP;echo", "$(true)", ""] {
        host.files.insert(
            "/etc/default/ufw".into(),
            format!("DEFAULT_INPUT_POLICY={policy}"),
        );
        host.check("", Verdict::Unknown);
    }
    host.files.clear();
    host.check("", Verdict::Unknown);
}

#[test]
fn firewalld_precedes_ufw_and_needs_all_ports_in_the_selected_zone() {
    let mut host = Recorded::running("home");
    host.check("firewalld", Verdict::Allowed);
    host.replies
        .insert("--get-zone-of-interface=wlan0".into(), "no zone".into());
    host.replies
        .insert("--get-default-zone".into(), "home".into());
    host.check("firewalld", Verdict::Allowed);
    host.replies.insert("--help".into(), "--query-panic".into());
    for (list, expected) in [
        ("target: ACCEPT", Verdict::Allowed),
        (
            "target: default\n ports: 13337/tcp 13337/udp",
            Verdict::NotAllowed,
        ),
        (
            "target: DROP\n ports: 13337/udp 13338/udp",
            Verdict::NotAllowed,
        ),
        ("target: default\n ports:", Verdict::NotAllowed),
        ("not authorized", Verdict::Unknown),
    ] {
        host.replies
            .insert("--zone=home --list-all".into(), list.into());
        host.check("firewalld", expected);
    }
    for zone in ["", "home;id", "home\nother", "a.b", &"z".repeat(65)] {
        Recorded::running(zone).check("firewalld", Verdict::Unknown);
    }
    for arg in ["--query-panic", "--query-lockdown"] {
        let mut host = Recorded::running("home");
        host.replies.insert(arg.into(), "yes".into());
        host.check("firewalld", Verdict::Managed);
        host.replies.remove(arg);
        host.check("firewalld", Verdict::Unknown);
    }
}

#[test]
fn rich_rules_cover_each_private_range() {
    let mut list = String::from("target: default\n  ports: 13337/tcp 13337/udp\n  rich rules:\n");
    for range in RANGES {
        assert_eq!(coverage(&list, &target()), Some(Verdict::NotAllowed));
        list+=&format!("    rule family=\"ipv4\" source address=\"{range}\" port port=\"13338\" protocol=\"udp\" accept\n");
    }
    assert_eq!(coverage(&list, &target()), Some(Verdict::Allowed));
}

#[test]
fn steam_reads_host_files_and_launches_only_through_the_named_bus() {
    assert_eq!(
        Location::detect(false, Some("pressure-vessel"), None),
        Location::Steam(None)
    );
    let mut host = Recorded::running("home");
    host.steam = true;
    host.check("", Verdict::Unknown);
    host.files = host
        .files
        .into_iter()
        .map(|(p, v)| (format!("/run/host{p}"), v))
        .collect();
    host.check("ufw", Verdict::Suspected);
    host.bus = Some("com.example.Host".into());
    host.check("firewalld", Verdict::Allowed);
    host.replies.insert("--state".into(), "not running".into());
    host.check("ufw", Verdict::Suspected);
}

#[test]
fn a_short_terminal_command_for_each_firewall() {
    let mut game = target();
    game.udp_ports.clear();
    let command =
        |host: &Recorded, game: &Target| read(host, game, NETWORK, &AtomicBool::new(false)).command;
    let ufw = Recorded::new();
    let firewalld = Recorded::running("home");
    let base = "sudo ufw allow from 192.168.0.0/16 to any port 13337";
    assert_eq!(command(&ufw, &game), base);
    let line = "sudo firewall-cmd --zone=home --add-port=13337/tcp --add-port=13337/udp";
    assert_eq!(
        command(&firewalld, &game),
        format!("{line} && {line} --permanent")
    );
    game.udp_ports = vec![14000, 13339, 13338, 13338, 13337];
    assert_eq!(
        command(&ufw, &game),
        format!(
            "{base} && sudo ufw allow proto udp from 192.168.0.0/16 to any port 13338:13339,14000"
        )
    );
    let line = format!("{line} --add-port=13338/udp --add-port=13339/udp --add-port=14000/udp");
    assert_eq!(
        command(&firewalld, &game),
        format!("{line} && {line} --permanent")
    );
}

#[test]
fn prompt_status_only_decides_refusal_or_no_prompt() {
    let mut host = Recorded::running("home");
    let fix = |host: &Recorded| change(host, &target(), NETWORK);
    assert_eq!(fix(&host).result, "no_prompt");
    for code in 0..=255 {
        host.answer = Some((code, "changing\nreading\nallowed\n".into()));
        let outcome = fix(&host);
        match code {
            126 => {
                assert_eq!(outcome.result, "refused");
                assert!(outcome.report.is_none());
            }
            127 => {
                assert_eq!(outcome.result, "no_prompt");
                assert!(!outcome.report.unwrap().command.is_empty());
            }
            _ => assert_eq!(outcome.result, "done"),
        }
    }
    for (text, expected) in [
        ("", "unknown"),
        ("changing\nreading\nnot_allowed\n", "not_fixed"),
        ("changing\nreading\nmanaged\n", "managed"),
    ] {
        host.answer = Some((0, text.into()));
        assert_eq!(fix(&host).result, expected);
    }
    host.steam = true;
    assert_eq!(fix(&host).result, "no_prompt");
}

#[test]
fn ufw_confirmation_requires_the_same_ports_and_unchanged_files() {
    let mut host = Recorded::new();
    let network = NETWORK;
    let mut game = target();
    // Keep this process-wide confirmation distinct from concurrent reading tests.
    game.udp_ports.push(15555);
    let mut second = game.clone();
    second.path = "/another/game".into();
    host.answer = Some((0, "changing\nreading\nallowed\n".into()));
    host.stamp = Some(vec![1]);
    let verdict =
        |host: &Recorded, game: &Target| read(host, game, network, &AtomicBool::new(false)).verdict;
    assert_eq!(change(&host, &game, network).result, "done");
    assert_eq!(verdict(&host, &game), Verdict::Allowed);
    assert_eq!(verdict(&host, &second), Verdict::Allowed);
    game.udp_ports.push(14444);
    assert_eq!(verdict(&host, &game), Verdict::Suspected);
    game.udp_ports.pop();
    host.stamp = Some(vec![2]);
    assert_eq!(verdict(&host, &game), Verdict::Suspected);
}

#[test]
fn terminal_commands_require_a_known_range_or_zone_and_bound_the_lists() {
    let mut game = target();
    game.udp_ports.clear();
    let line = |host: &Recorded, ip, game: &Target| {
        read(
            host,
            game,
            Some((ip, NETWORK.unwrap().1)),
            &AtomicBool::new(false),
        )
        .command
    };
    let host = Recorded::new();
    for (ip, range) in [
        ("10.2.1.3", "10.0.0.0/8"),
        ("172.31.255.254", "172.16.0.0/12"),
        ("192.168.4.2", "192.168.0.0/16"),
    ] {
        assert_eq!(
            line(&host, ip.parse().unwrap(), &game),
            format!("sudo ufw allow from {range} to any port 13337")
        );
    }
    assert!(line(&host, Ipv4Addr::LOCALHOST, &game).is_empty());
    assert!(line(&Recorded::running(""), NETWORK.unwrap().0, &game).is_empty());
    let long = line(
        &Recorded::running(&"z".repeat(64)),
        NETWORK.unwrap().0,
        &game,
    );
    assert!(!long.is_empty() && long.len() <= 200);
    game.udp_ports = (65408..=65535).collect();
    let command = line(&host, NETWORK.unwrap().0, &game);
    assert_eq!(command.matches(" && ").count(), 9);
    assert!(command.contains("65408:65422 && "));
    assert!(command.ends_with("65528:65535"));
}

#[test]
fn a_failed_launcher_is_distinct_from_a_host_without_a_firewall() {
    let mut host = Recorded::new();
    host.steam = true;
    host.bus = Some("com.example.Host".into());
    let fix = |host: &Recorded| change(host, &target(), NETWORK).result;
    assert_eq!(fix(&host), "no_prompt");
    host.replies.insert("/usr/bin/true".into(), String::new());
    assert_eq!(fix(&host), "unknown");
}
