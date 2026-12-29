use std::num::{NonZeroU16, NonZeroU32};
use std::sync::atomic::AtomicBool;

use serde_json::{json, Value};

use super::change::{apply, names, plan, Own, Plan};
use super::*;

const INDEX: NonZeroU32 = NonZeroU32::new(19).unwrap();

fn verdict(facts: &str, target: &Target) -> Verdict {
    report(facts, target).verdict
}

fn fixtures() -> Value {
    serde_json::from_str(include_str!("fixtures.json")).unwrap()
}

fn target(fixtures: &Value) -> Target {
    let port = u16::try_from(fixtures["port"].as_u64().unwrap()).unwrap();
    Target::new(
        fixtures["path"].as_str().unwrap(),
        NonZeroU16::new(port).unwrap(),
        fixtures["name"].as_str().unwrap(),
    )
}

fn own(facts: &Value) -> Vec<Own> {
    let text = |own: &Value, name: &str| own[name].as_str().unwrap().to_owned();
    facts["own"]
        .as_array()
        .unwrap()
        .iter()
        .map(|own| Own {
            name: text(own, "name"),
            program: text(own, "program"),
            allow: text(own, "action") == "Allow",
            profiles: profile_bits(&text(own, "profiles")),
        })
        .collect()
}

fn bits(profiles: &Value) -> u8 {
    texts(profiles)
        .unwrap()
        .iter()
        .fold(0, |bits, name| bits | profile_bit(name))
}

/// Every fixture, with its name, facts and what must come out.
fn each_case(mut check: impl FnMut(&str, &Target, &Value, &str)) {
    let fixtures = fixtures();
    let target = target(&fixtures);
    let cases = fixtures["cases"].as_array().unwrap();
    assert!(cases.len() >= 30);
    for case in cases {
        let id = fixtures["id"].as_str().unwrap();
        check(case["case"].as_str().unwrap(), &target, case, id);
    }
}

#[test]
fn every_fixture_has_its_verdict_and_details() {
    each_case(|label, target, case, _| {
        let mut shared = job::Shared::new();
        let subject = shared.begin(job::Work::Read);
        let report = report(&case["facts"].to_string(), target);
        shared.end(job::Work::Read, subject, Some(report), "");
        let state = shared.state();
        for key in ["verdict", "blocking", "allowed", "networks"] {
            assert_eq!(state[key], case[key], "{label}: {key}");
        }
    });
}

#[test]
fn the_change_does_to_a_fake_store_what_each_fixture_says() {
    each_case(|label, target, case, id| {
        let mut mine = own(&case["facts"]);
        // Facts that cannot be read change nothing.
        let facts = Facts::parse(&case["facts"]);
        let chosen = facts
            .as_ref()
            .and_then(|facts| plan(facts, &mine, target, id));
        let expected = (case["plan"]["abort"] != true).then(|| Plan {
            disable: texts(&case["plan"]["disable"]).unwrap(),
            profiles: bits(&case["plan"]["profiles"]),
        });
        assert_eq!(chosen, expected, "{label}");
        let (Some(mut facts), Some(chosen)) = (facts, chosen) else {
            return;
        };
        let before = untouched(&facts, id, &case["plan"]);
        apply(&mut facts, &mut mine, &chosen, target, id);
        assert_eq!(untouched(&facts, id, &case["plan"]), before, "{label}");
        for (name, _) in names(id) {
            let made = facts.rules.iter().filter(|rule| rule.name == name).count();
            let kept = case["facts"]["rules"].to_string().matches(&name).count();
            let wanted = if chosen.profiles == 0 { kept } else { 1 };
            assert_eq!(made, wanted, "{label}: {name}");
        }
        // What the change makes counts in the reading, unless policy stands in the way.
        let after = facts.report(target).verdict;
        if case["verdict"] == "managed" {
            assert_eq!(after, Verdict::Managed, "{label}");
        } else {
            assert_eq!(after, Verdict::Allowed, "{label}");
        }
        // A second run chooses the same two rules and nothing more to disable.
        let again = plan(&facts, &mine, target, id).unwrap();
        assert_eq!(again.profiles, chosen.profiles, "{label}");
        assert_eq!(again.disable, Vec::<String>::new(), "{label}");
    });
}

/// The rules that a plan leaves alone, as name and whether each is enabled.
fn untouched(facts: &Facts, id: &str, plan: &Value) -> Vec<(String, bool)> {
    let disabled = plan["disable"].as_array().unwrap();
    let ours = names(id).map(|(name, _)| name);
    facts
        .rules
        .iter()
        .filter(|rule| !ours.contains(&rule.name))
        .filter(|rule| !disabled.iter().any(|name| name == rule.name.as_str()))
        .map(|rule| (rule.name.clone(), rule.enabled))
        .collect()
}

#[test]
fn facts_that_cannot_be_read_are_unknown() {
    let fixtures = fixtures();
    let target = target(&fixtures);
    let good = fixtures["cases"][0]["facts"].clone();
    assert_eq!(verdict(&good.to_string(), &target), Verdict::Allowed);
    for text in [
        "",
        "{}",
        "[]",
        "null",
        "Get-NetFirewallRule : Access denied",
    ] {
        assert_eq!(verdict(text, &target), Verdict::Unknown, "{text:?}");
    }
    for member in ["filters", "profiles", "networks", "rules"] {
        let mut facts = good.clone();
        facts.as_object_mut().unwrap().remove(member);
        assert_eq!(verdict(&facts.to_string(), &target), Verdict::Unknown);
    }
    for (pointer, value) in [
        ("/filters", json!(0)),
        ("/networks/0", json!("Unheard")),
        ("/profiles/1/enabled", json!("NotConfigured")),
        ("/profiles/1/allowInbound", json!("")),
        ("/profiles", json!([])),
        ("/rules/0/protocol", json!(null)),
        ("/rules/0/localPorts", json!(13337)),
    ] {
        let mut facts = good.clone();
        *facts.pointer_mut(pointer).unwrap() = value;
        let read = verdict(&facts.to_string(), &target);
        assert_eq!(read, Verdict::Unknown, "{pointer}");
    }
    // A value that is missing from a Block must not leave the path open.
    let cases = fixtures["cases"].as_array().unwrap();
    let blocked = cases
        .iter()
        .find(|case| case["case"] == "a Block for this path")
        .unwrap()["facts"]
        .clone();
    assert_eq!(verdict(&blocked.to_string(), &target), Verdict::Blocked);
    let at = blocked["rules"]
        .as_array()
        .unwrap()
        .iter()
        .position(|rule| rule["action"] == "Block")
        .unwrap();
    for (member, value) in [
        ("name", json!("")),
        ("source", json!("")),
        ("action", json!("")),
        ("action", json!("NotConfigured")),
        ("enabled", json!("")),
        ("direction", json!("")),
        ("profiles", json!("")),
        ("profiles", json!("Private, Unheard")),
        ("protocol", json!("")),
        ("program", json!("")),
        ("localPorts", json!([])),
        ("localPorts", json!("")),
        ("remoteAddresses", json!([])),
        ("remoteAddresses", json!([""])),
    ] {
        let mut facts = blocked.clone();
        facts["rules"][at][member] = value.clone();
        let read = verdict(&facts.to_string(), &target);
        assert_eq!(read, Verdict::Unknown, "{member} {value}");
    }
    // A rule for another protocol has no ports.
    let mut facts = blocked.clone();
    facts["rules"][at]["protocol"] = json!("ICMPv4");
    facts["rules"][at]["localPorts"] = json!([]);
    assert_eq!(verdict(&facts.to_string(), &target), Verdict::Allowed);
    // PowerShell may write a list of one as the item alone.
    let mut facts = good.clone();
    facts["networks"] = json!("Private");
    facts["rules"][0]["localPorts"] = json!("Any");
    assert_eq!(verdict(&facts.to_string(), &target), Verdict::Allowed);
}

#[test]
fn a_path_is_compared_character_by_character_without_its_case() {
    let fixtures = fixtures();
    let port = NonZeroU16::new(13337).unwrap();
    let verdict_of = |asked: &str, ruled: &str| {
        let mut facts = fixtures["cases"][0]["facts"].clone();
        for rule in facts["rules"].as_array_mut().unwrap() {
            rule["program"] = json!(ruled);
        }
        verdict(&facts.to_string(), &Target::new(asked, port, "Game"))
    };
    // The last letter of a word has a lower case of its own, which must not set the two apart.
    let [upper, lower] = [r"C:\ΟΣ\game.exe", r"C:\οσ\game.exe"];
    assert_eq!(verdict_of(upper, lower), Verdict::Allowed);
    assert_eq!(verdict_of(lower, upper), Verdict::Allowed);
    assert_eq!(verdict_of(upper, r"C:\οδ\game.exe"), Verdict::NotAllowed);
}

/// The text that a script decodes from the literal assigned to `variable`.
fn decoded(script: &str, variable: &str) -> String {
    let start =
        format!("{variable} = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('");
    let (_, rest) = script.split_once(&start).unwrap();
    let (literal, _) = rest.split_once('\'').unwrap();
    let bytes = script::decode(literal).unwrap();
    let units: Vec<u16> = bytes
        .chunks(2)
        .map(|pair| u16::from_le_bytes([pair[0], pair[1]]))
        .collect();
    String::from_utf16(&units).unwrap()
}

/// The script without the three values that went into it.
fn without_values(script: &str) -> String {
    script
        .lines()
        .map(|line| match line.split_once("FromBase64String('") {
            Some((head, _)) => head,
            None if line.starts_with("$port = ") => "$port",
            None => line,
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[test]
fn a_path_and_a_name_go_into_a_script_as_data() {
    let port = NonZeroU16::new(13337).unwrap();
    let plain = Target::new(r"C:\Games\game.exe", port, "Game");
    for text in [
        r"C:\Program Files\A game\game.exe",
        r#"C:\"quoted"\it's\game.exe"#,
        r"C:\$env:TEMP\$(Stop-Computer)\`n\game.exe",
        r"C:\a;b & c\game.exe",
        "C:\\Jeux d'été\\Игра\\ゲーム 🎮\\game.exe",
        "C:\\curly \u{2018}quotes\u{2019}\\game.exe",
        "C:\\trailing\\",
        "'); Remove-Item C:\\ -Recurse; ('",
    ] {
        let target = Target::new(text, port, text);
        for build in [script::query, script::fix] {
            let script = build(&target, INDEX);
            assert_eq!(decoded(&script, "$path"), target.path(), "{text}");
            assert_eq!(decoded(&script, "$title"), target.title(), "{text}");
            assert_eq!(
                without_values(&script),
                without_values(&build(&plain, INDEX)),
                "{text}"
            );
        }
    }
}

#[test]
fn a_script_has_the_path_it_was_asked_about_and_the_port_and_index_as_numbers() {
    let port = NonZeroU16::new(65535).unwrap();
    let target = Target::new("C:/Games/game.exe", port, "a\u{0}b\r\nc|d\u{7f}");
    let script = script::fix(&target, INDEX);
    assert_eq!(decoded(&script, "$path"), r"C:\Games\game.exe");
    assert_eq!(decoded(&script, "$title"), "abcd");
    assert!(script.contains("\n$port = 65535\n"));
    let own = std::env::current_exe().unwrap();
    assert_ne!(decoded(&script, "$path"), own.to_str().unwrap());
    for hole in ["@PATH@", "@PORT@", "@TITLE@", "@INDEX@"] {
        assert!(!script.contains(hole));
    }
    assert_eq!(
        Target::new("/g", port, &"é".repeat(65)).title(),
        "é".repeat(64)
    );
    // The system's modules and programs alone, before anything that could load or run one.
    for script in [script, script::query(&target, INDEX)] {
        assert!(script.contains("\n$index = 19\n"));
        assert!(script.contains("Get-NetConnectionProfile | Where-Object { $_.InterfaceIndex -eq $index } | ForEach-Object"));
        let lines: Vec<&str> = script.lines().skip(1).take(2).collect();
        let wanted = [
            r"$env:PSModulePath = $PSHOME + '\Modules'",
            "$env:PATH = $PSHOME",
        ];
        assert_eq!(lines, wanted);
    }
}

#[test]
fn only_the_query_reads_display_names() {
    let target = Target::new(
        r"C:\Games\game.exe",
        NonZeroU16::new(13337).unwrap(),
        "Game",
    );
    assert!(script::query(&target, INDEX)
        .contains("displayName = [string]$rule.DisplayName -replace '(?s)^(.{256}).*', '$1'"));
    let fix = script::fix(&target, INDEX);
    assert!(!fix.contains("$rule.DisplayName"));
    // FNV-1a over the elevated script before the query added display names and the network filter.
    let original = fix.replace("$index = 19\n", "").replace(
        " | Where-Object { $_.InterfaceIndex -eq $index } | ForEach-Object { [string]$_.NetworkCategory }",
        " | ForEach-Object { [string]$_.NetworkCategory }",
    );
    let hash = original.bytes().fold(0xcbf29ce484222325u64, |hash, byte| {
        (hash ^ u64::from(byte)).wrapping_mul(0x100000001b3)
    });
    assert_eq!(hash, 0x50036fe6c407d78c);
}

#[cfg(unix)]
#[test]
fn display_names_do_not_truncate_a_large_report() {
    use std::io::Write;
    use std::process::Command;

    let fixtures = fixtures();
    let target = target(&fixtures);
    let mut facts = fixtures["cases"]
        .as_array()
        .unwrap()
        .iter()
        .find(|case| case["case"] == "two Blocks in reading order")
        .unwrap()["facts"]
        .clone();
    let mut block = facts["rules"].as_array_mut().unwrap().pop().unwrap();
    block.as_object_mut().unwrap().remove("displayName");
    facts["rules"] = Value::Array(vec![block; 3100]);
    let before = script::base64(facts.to_string().as_bytes()).len();
    assert!((1_000_000..=1_048_576).contains(&before), "{before}");

    // Each UTF-16 unit takes six bytes in JSON before Base64 encoding.
    for rule in facts["rules"].as_array_mut().unwrap() {
        rule["displayName"] = json!("\u{1}".repeat(256));
    }
    let encoded = script::base64(facts.to_string().as_bytes());
    let path = std::env::temp_dir().join(format!("firewall-report-{}", std::process::id()));
    std::fs::File::create_new(&path)
        .unwrap()
        .write_all(encoded.as_bytes())
        .unwrap();
    let mut command = Command::new("cat");
    command.arg(&path);
    let text = system::output(command, READ_LIMIT, &AtomicBool::new(false));
    std::fs::remove_file(path).unwrap();
    let bytes = script::decode(&text.unwrap()).unwrap();
    let reading = report(std::str::from_utf8(&bytes).unwrap(), &target);
    assert_eq!(reading.verdict, Verdict::Blocked);
    assert_eq!(reading.blocking, vec![" ".repeat(128); 4]);
}

#[test]
fn the_pair_is_made_before_a_block_is_switched_off() {
    let script = script::fix(&target(&fixtures()), INDEX);
    let at = |cmdlet: &str| script.find(cmdlet).unwrap();
    assert!(at("New-NetFirewallRule") < at("Disable-NetFirewallRule"));
}

/// A [`System`] that must not be asked for more than the user's variables and .NET Framework key.
struct Unasked(Option<Vec<String>>, Option<Vec<String>>);

impl System for Unasked {
    fn query(&self, _: &str, _: Duration, _: &AtomicBool) -> Option<String> {
        panic!("no reading")
    }

    fn elevate(&self, _: &str, _: Duration) -> Prompt {
        panic!("no prompt")
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        self.0.clone()
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        self.1.clone()
    }
}

#[test]
fn no_prompt_while_a_users_variable_could_load_a_library() {
    let target = target(&fixtures());
    let refused = Outcome {
        report: None,
        result: "unknown",
    };
    for name in [
        "COR_ENABLE_PROFILING",
        "cor_profiler_path",
        "COMPlus_Version",
        "APPDOMAIN_MANAGER_ASM",
        "APPDOMAIN_MANAGER_TYPE",
        "windir",
        "WINDIR",
        "SystemRoot",
        "systemroot",
    ] {
        let system = Unasked(Some(vec!["Path".into(), name.into()]), Some(Vec::new()));
        assert_eq!(change(&system, &target, Some(INDEX)), refused, "{name}");
    }
    let unreadable = Unasked(None, Some(Vec::new()));
    assert_eq!(
        change(&unreadable, &target, Some(INDEX)),
        refused,
        "unreadable"
    );
    for name in [
        "CORE",
        "COR",
        "XCOR_",
        "DOTNET_ROOT",
        "CORECLR_PROFILER",
        "Путь",
        "COMPLUS",
        "SystemDrive",
        "windir2",
        "MySystemRoot",
        "Version",
    ] {
        assert!(!unsafe_variable(name), "{name}");
    }
}

#[test]
fn no_prompt_while_the_users_framework_key_could_load_a_library() {
    let target = target(&fixtures());
    let refused = Outcome {
        report: None,
        result: "unknown",
    };
    let variables = Some(vec!["Path".into()]);
    for name in [
        "COR_ENABLE_PROFILING",
        "COR_PROFILER",
        "cor_profiler_path",
        "Version",
        "VERSION",
        "InstallRoot",
        "installroot",
    ] {
        let system = Unasked(variables.clone(), Some(vec![name.into()]));
        assert_eq!(change(&system, &target, Some(INDEX)), refused, "{name}");
    }
    let unreadable = Unasked(variables, None);
    assert_eq!(
        change(&unreadable, &target, Some(INDEX)),
        refused,
        "unreadable"
    );
    for name in [
        "Enable64Bit",
        "DbgJITDebugLaunchSetting",
        "COR",
        "XCOR_",
        "Versions",
        "InstallRoot64",
    ] {
        assert!(!unsafe_setting(name), "{name}");
    }
}

#[test]
fn a_program_that_no_rule_can_name_is_neither_asked_about_nor_changed() {
    let fixtures = fixtures();
    let port = NonZeroU16::new(13337).unwrap();
    let system = Unasked(Some(Vec::new()), Some(Vec::new()));
    let unknown = Outcome {
        report: Some(Report::UNKNOWN),
        result: "unknown",
    };
    for folder in [
        "%OS%", "50%", "a\"b", "a<b", "a>b", "a|b", "a*b", "a?b", "a\nb",
    ] {
        let target = Target::new(&format!(r"C:\{folder}\game.exe"), port, "Game");
        let cancel = AtomicBool::new(false);
        assert_eq!(
            read(&system, &target, Some(INDEX), &cancel),
            Report::UNKNOWN
        );
        assert_eq!(change(&system, &target, Some(INDEX)), unknown, "{folder}");
        // Not even with facts that would allow it.
        let mut facts = fixtures["cases"][0]["facts"].clone();
        for rule in facts["rules"].as_array_mut().unwrap() {
            rule["program"] = json!(target.path());
        }
        assert_eq!(verdict(&facts.to_string(), &target), Verdict::Unknown);
    }
    let long = Target::new(r"\\?\C:\Games\game.exe", port, "Game");
    let mut facts = fixtures["cases"][0]["facts"].clone();
    for rule in facts["rules"].as_array_mut().unwrap() {
        rule["program"] = json!(long.path());
    }
    assert_eq!(verdict(&facts.to_string(), &long), Verdict::Allowed);
}

#[test]
fn the_longest_elevated_command_line_is_short() {
    let port = NonZeroU16::new(65535).unwrap();
    // The longest path without the long path prefix, and a name of characters that take two
    // UTF-16 units each.
    let path = format!("C:\\{}", "p".repeat(256));
    let target = Target::new(&path, port, &"\u{1F3AE}".repeat(64));
    let line = script::command_line(&script::fix(&target, INDEX));
    println!("elevated command line: {} characters", line.len());
    assert!(line.len() <= 10_000, "{} characters", line.len());
}

/// `command_line` puts a script between double quotes, and Windows would end it at another one.
#[test]
fn a_shipped_script_has_no_double_quote_and_no_comment() {
    let fixtures = fixtures();
    let target = target(&fixtures);
    for script in [script::query(&target, INDEX), script::fix(&target, INDEX)] {
        assert!(!script.contains('"'));
        assert!(script.is_ascii());
        assert!(script
            .lines()
            .all(|line| !line.is_empty() && !line.starts_with('#') && line == line.trim()));
        let line = script::command_line(&script);
        assert_eq!(
            line,
            format!("-NoProfile -NonInteractive -Command \"{script}\"")
        );
    }
}

#[test]
fn base64_matches_known_values() {
    for (text, encoded) in [
        ("", ""),
        ("A", "QQA="),
        ("AB", "QQBCAA=="),
        ("ABC", "QQBCAEMA"),
    ] {
        assert_eq!(script::encoded(text), encoded);
        let wide: Vec<u8> = text.encode_utf16().flat_map(u16::to_le_bytes).collect();
        assert_eq!(script::decode(encoded), Some(wide));
    }
    assert_eq!(script::decode("not base64!"), None);
}

/// A [`System`] whose prompt and firewall the test chooses.
struct Fake {
    refuse: bool,
    facts: Option<String>,
}

impl System for Fake {
    fn query(&self, _: &str, limit: Duration, _: &AtomicBool) -> Option<String> {
        assert_eq!(limit, READ_LIMIT);
        self.facts.clone()
    }

    fn elevate(&self, _: &str, wait: Duration) -> Prompt {
        assert_eq!(wait, CHANGE_WAIT);
        if self.refuse {
            Prompt::Refused
        } else {
            Prompt::Answered
        }
    }

    fn user_environment(&self) -> Option<Vec<String>> {
        Some(vec!["Path".into(), "TEMP".into()])
    }

    fn user_framework(&self) -> Option<Vec<String>> {
        Some(vec!["Enable64Bit".into()])
    }
}

#[test]
fn the_result_comes_from_a_new_reading() {
    let fixtures = fixtures();
    let target = target(&fixtures);
    let facts_of = |verdict: &str| {
        let cases = fixtures["cases"].as_array().unwrap();
        let case = cases.iter().find(|case| case["verdict"] == verdict);
        case.unwrap()["facts"].to_string()
    };
    for (verdict, result) in [
        ("allowed", "done"),
        ("blocked", "not_fixed"),
        ("not_allowed", "not_fixed"),
        ("managed", "managed"),
        ("unknown", "unknown"),
    ] {
        let system = Fake {
            refuse: false,
            facts: Some(facts_of(verdict)),
        };
        let outcome = change(&system, &target, Some(INDEX));
        assert_eq!(outcome.result, result, "{verdict}");
        assert_eq!(outcome.report.map(|r| r.verdict.name()), Some(verdict));
    }
    let unread = Fake {
        refuse: false,
        facts: None,
    };
    assert_eq!(change(&unread, &target, Some(INDEX)).result, "unknown");
    // A refusal needs no reading.
    let refused = Fake {
        refuse: true,
        facts: Some(facts_of("allowed")),
    };
    let expected = Outcome {
        report: None,
        result: "refused",
    };
    assert_eq!(change(&refused, &target, Some(INDEX)), expected);
}
