//! Exercise the embedded script without an elevation program or a system firewall.
//! Substitute both tool paths and shorten the change deadline for hung tools.
use serde_json::Value;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::Command;

struct Root(PathBuf);

impl Root {
    fn new() -> Self {
        let mut nonce = [0u8; 8];
        getrandom::fill(&mut nonce).unwrap();
        let dir = std::env::current_exe()
            .unwrap()
            .with_file_name(format!("test-{:x}", u64::from_ne_bytes(nonce)));
        fs::create_dir(&dir).unwrap();
        for tool in ["ufw", "firewall-cmd"] {
            let path = dir.join(tool);
            fs::write(&path, include_str!("fake.py")).unwrap();
            fs::set_permissions(path, fs::Permissions::from_mode(0o700)).unwrap();
        }
        Self(dir)
    }

    fn script(&self) -> String {
        let root = self.0.to_str().unwrap();
        let script = include_str!("apply.sh")
            .replace("/usr/bin/ufw", &format!("{root}/ufw"))
            .replace("/usr/sbin/ufw", &format!("{root}/ufw"))
            .replace("/usr/bin/firewall-cmd", &format!("{root}/firewall-cmd"));
        for forbidden in [
            "/usr/bin/ufw",
            "/usr/sbin/ufw",
            "/usr/bin/firewall-cmd",
            "\"/etc\"",
            "pkexec",
        ] {
            assert!(!script.contains(forbidden));
        }
        script
    }

    fn run(&self, script: &str, args: &[&str]) -> (i32, String) {
        let mut shell = Command::new("/bin/sh");
        shell
            .env_clear()
            .args(["-s", "--", "allow-local-players"])
            .args(args);
        super::process::prompt(shell, script).unwrap()
    }

    fn apply(&self, args: &[&str]) -> String {
        let (code, text) = self.run(self.script().trim_end(), args);
        assert_eq!(code, 0, "{text}");
        text.lines().last().unwrap().to_owned()
    }

    fn store(&self) -> Value {
        serde_json::from_slice(&fs::read(self.0.join("store")).unwrap()).unwrap()
    }

    fn put(&self, name: &str, text: &str) {
        fs::write(self.0.join(name), text).unwrap();
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

#[test]
fn admin_denies_stop_ufw_before_the_first_addition() {
    for row in [
        "14333/tcp DENY IN 10.0.0.0/8",
        "14300:14340,15000/udp DENY IN 192.168.0.0/16",
        "15555/udp on wlan0 REJECT IN 172.18.1.1",
        "14333/tcp (Game) LIMIT IN Anywhere",
        "Anywhere DENY IN 10.2.3.0/24",
        "Anywhere DENY IN 10.0.0.0/8/tcp",
        "Anywhere on wlan0 DENY IN 10.1.0.0/16/udp",
    ] {
        let root = Root::new();
        root.put("rows", row);
        assert_eq!(
            root.apply(&["ufw", "14333", "15555"]),
            "not_allowed",
            "{row}"
        );
        assert_eq!(root.store()["ufw"], serde_json::json!([]), "{row}");
    }
}

#[test]
fn other_protocols_and_restricted_allows_leave_all_six_ufw_rules_missing() {
    let root = Root::new();
    root.put(
        "rows",
        "Anywhere DENY IN 198.51.100.2/gre
Anywhere DENY IN 10.2.3.4/gre
Anywhere ALLOW IN 198.51.100.0/24/esp
Anywhere ALLOW IN 192.168.1.9/esp
224.0.0.0/4/igmp ALLOW IN 192.168.1.0/24/igmp
Anywhere on wlan0 ALLOW IN 10.0.0.0/8/udp
Anywhere ALLOW IN 10.0.0.0/8 1234/udp
192.168.1.9 ALLOW IN 10.0.0.0/8/tcp",
    );
    assert_eq!(root.apply(&["ufw", "14333", "15555"]), "allowed");
    assert_eq!(root.store()["ufw"].as_array().unwrap().len(), 6);
}

#[test]
fn ufw_source_protocol_limits_coverage_to_udp() {
    for (row, count) in [
        ("Anywhere ALLOW IN 10.0.0.0/8/udp", 5),
        ("Anywhere/udp ALLOW IN Anywhere/udp", 3),
    ] {
        let root = Root::new();
        root.put("rows", row);
        assert_eq!(root.apply(&["ufw", "14333", "15555"]), "allowed");
        let state = root.store();
        let added = state["ufw"].as_array().unwrap();
        assert_eq!(added.len(), count, "{row}");
        assert_eq!(added[0], serde_json::json!(["tcp", "10.0.0.0/8", "14333"]));
        assert_eq!(added.iter().filter(|rule| rule[0] == "tcp").count(), 3);
    }
}

#[test]
fn ufw_preserves_a_logged_allow_in_a_padded_column() {
    let root = Root::new();
    root.put(
        "rows",
        "14333/tcp                  ALLOW IN    10.0.0.0/8                 (log)",
    );
    assert_eq!(root.apply(&["ufw", "14333", "15555"]), "allowed");
    let state = root.store();
    let added = state["ufw"].as_array().unwrap();
    assert_eq!(added.len(), 5);
    assert_eq!(
        added[0],
        serde_json::json!(["udp", "10.0.0.0/8", "14333,15555"])
    );
}

#[test]
fn unrelated_rows_leave_ufw_free_to_add_only_missing_ports() {
    let root = Root::new();
    root.put(
        "rows",
        "22/tcp DENY IN Anywhere
80/tcp on wlan0 REJECT IN Anywhere
22/tcp (OpenSSH) LIMIT IN Anywhere
14333/tcp DENY OUT Anywhere
14333/tcp DENY FWD Anywhere
14333/udp DENY IN 198.51.100.0/24
14333/udp (v6) DENY IN Anywhere (v6)
14333/udp DENY IN 2001:db8:1:2:3:4:5:6
Anywhere/gre DENY IN Anywhere/gre
15555/tcp DENY IN Anywhere
14333/tcp ALLOW IN 10.0.0.0/8 # administrator
14333/udp ALLOW IN 10.0.0.0/8
15555/udp on eth0 ALLOW IN 10.0.0.0/8",
    );
    let args = ["ufw", "14333", "15555"];
    assert_eq!(root.apply(&args), "allowed");
    let first = root.store();
    let rows = first["ufw"].as_array().unwrap();
    assert_eq!(rows.len(), 5);
    assert_eq!(rows[0], serde_json::json!(["udp", "10.0.0.0/8", "15555"]));
    assert_eq!(root.apply(&args), "allowed");
    assert_eq!(first, root.store());
    assert_eq!(root.apply(&["ufw", "14334", "15555"]), "allowed");
    let later = root.store();
    let added = later["ufw"].as_array().unwrap();
    assert_eq!(added.len(), 11);
    assert!(added.starts_with(rows));
}

#[test]
fn a_partial_ufw_change_is_completed_on_retry() {
    let root = Root::new();
    let args = ["ufw", "14333", "15555"];
    root.put("fail", "allow proto udp from 10.0.0.0/8");
    assert_eq!(root.apply(&args), "not_allowed");
    assert_eq!(root.store()["ufw"].as_array().unwrap().len(), 1);
    fs::remove_file(root.0.join("fail")).unwrap();
    assert_eq!(root.apply(&args), "allowed");
    assert_eq!(root.store()["ufw"].as_array().unwrap().len(), 6);
}

#[test]
fn ufw_splits_128_extra_ports_at_the_multiport_limit() {
    let root = Root::new();
    let extras: Vec<_> = (15000..15128).map(|n| n.to_string()).collect();
    let mut args = vec!["ufw", "14333"];
    args.extend(extras.iter().map(String::as_str));
    assert_eq!(root.apply(&args), "allowed");
    let first = root.store();
    assert_eq!(first["ufw"].as_array().unwrap().len(), 30);
    assert_eq!(root.apply(&args), "allowed");
    assert_eq!(root.store(), first);
}

#[test]
fn invalid_arguments_never_reach_a_firewall() {
    let root = Root::new();
    for args in [
        &["ufw", "0"][..],
        &["ufw", "1", "65536"],
        &["ufw", "1;id"],
        &["firewalld", "home;id", "1"],
        &["firewalld", &"a".repeat(65), "1"],
        &["firewalld", "", "1"],
    ] {
        assert_eq!(root.apply(args), "unknown");
    }
    assert!(!root.0.join("store").exists());
}

#[test]
fn policy_or_zone_changes_during_the_prompt_stop_the_change() {
    for flag in ["--query-panic", "--query-lockdown"] {
        let root = Root::new();
        root.put(flag, "");
        assert_eq!(root.apply(&["firewalld", "home", "14333"]), "managed");
        assert!(!root.0.join("store").exists());
    }
    let root = Root::new();
    assert_eq!(root.apply(&["firewalld", "missing", "14333"]), "unknown");
    assert!(!root.0.join("store").exists());
}

#[test]
fn firewalld_shares_existing_rules_and_keeps_old_ports() {
    let root = Root::new();
    let rule =
        r#"rule family="ipv4" source address="10.0.0.0/8" port port="14333" protocol="tcp" accept"#;
    root.put(
        "store",
        &serde_json::json!({"runtime--zone=home":[rule]}).to_string(),
    );
    let game = ["firewalld", "home", "14333", "15555"];
    assert_eq!(root.apply(&game), "allowed");
    let first = root.store();
    assert_eq!(root.apply(&game), "allowed");
    assert_eq!(root.store(), first);
    assert_eq!(
        root.apply(&["firewalld", "home", "14334", "15555"]),
        "allowed"
    );
    let both = root.store();
    for scope in ["permanent--zone=home", "runtime--zone=home"] {
        let original = first[scope].as_array().unwrap();
        assert_eq!(original.len(), 9);
        let final_rules = both[scope].as_array().unwrap();
        assert_eq!(final_rules.len(), 15);
        assert!(final_rules.starts_with(original));
    }
    assert_eq!(both["runtime--zone=home"][0], rule);
}

#[test]
fn a_partial_firewalld_change_is_completed_on_retry() {
    let root = Root::new();
    let args = ["firewalld", "home", "14333", "15555"];
    root.put("fail", "--zone=home --add-rich-rule");
    assert_eq!(root.apply(&args), "not_allowed");
    let state = root.store();
    assert_eq!(state["permanent--zone=home"].as_array().unwrap().len(), 9);
    assert_eq!(state["runtime--zone=home"], serde_json::json!([]));
    fs::remove_file(root.0.join("fail")).unwrap();
    assert_eq!(root.apply(&args), "allowed");
    let state = root.store();
    assert_eq!(state["permanent--zone=home"], state["runtime--zone=home"]);
}

#[test]
fn a_truncated_script_cannot_start_the_change() {
    let root = Root::new();
    let source = root.script();
    let script = source.trim_end();
    for end in [script.len() / 2, script.len() - 1] {
        let (code, text) = root.run(&script[..end], &["ufw", "14333"]);
        assert_ne!(code, 0);
        assert_eq!(text, "");
        assert!(!root.0.join("store").exists());
    }
}

fn change_deadline() -> &'static str {
    include_str!("apply.sh")
        .lines()
        .find(|line| line.starts_with("deadline = "))
        .unwrap()
}

#[test]
fn change_leaves_time_to_signal_the_closing_reading() {
    let seconds: u64 = change_deadline()
        .strip_prefix("deadline = time.monotonic() + ")
        .unwrap()
        .parse()
        .unwrap();
    assert_eq!(seconds, 40);
    assert!(std::time::Duration::from_secs(seconds) < super::super::CHANGE_WAIT);
}

fn hang_after_storing(args: &[&str], addition: &str, verdict: &str) {
    let root = Root::new();
    root.put("hang", addition);
    let script = root
        .script()
        .replacen(change_deadline(), "deadline = time.monotonic() + 2", 1);
    let (code, text) = root.run(&script, args);
    assert_eq!(code, 0);
    assert!(root.0.join("hung").exists(), "{addition}");
    assert_eq!(text, format!("changing\nreading\n{verdict}\n"));
    if verdict == "not_allowed" {
        assert_eq!(root.apply(args), "allowed");
    }
}

#[test]
fn ufw_reads_back_after_a_hung_addition() {
    let args = ["ufw", "14333", "15555"];
    hang_after_storing(&args, "allow proto udp from 192.168.0.0/16", "allowed");
}

#[test]
fn ufw_retries_after_a_hung_partial_change() {
    let args = ["ufw", "14333", "15555"];
    hang_after_storing(&args, "allow proto tcp from 10.0.0.0/8", "not_allowed");
}

#[test]
fn firewalld_reads_back_after_a_hung_addition() {
    let args = ["firewalld", "home", "14333", "15555"];
    hang_after_storing(&args, "--zone=home --add-rich-rule", "allowed");
}

#[test]
fn firewalld_retries_after_a_hung_partial_change() {
    let args = ["firewalld", "home", "14333", "15555"];
    hang_after_storing(&args, "--permanent --add-rich-rule", "not_allowed");
}
