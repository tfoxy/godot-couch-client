use std::path::Path;

use serde_json::json;

use super::*;

const ID: &str = "0123456789abcdef0123456789abcdef";
/// What couch's `HostDiscovery.EncodeReply` writes, on .NET 10, for the reply of
/// `a_reply_is_what_the_dotnet_host_writes_with_the_id_after_it`.
const DOTNET: &str = r#"{"t":"couchcoop-host","v":1,"host":"192.168.1.5","port":13337,"url":"http://192.168.1.5:13337/?a=1\u0026b=\u0027\u002B\u0027","name":"Q\u0022B\\S/\u003C\u003E\u0026\u0027\u002B\u0060 \b\t\n\f\r\u000B\u001F\u007F Caf\u00E9 \u20AC\uD83C\uDFAE"}"#;

fn vectors(section: &str) -> Map<String, Value> {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../docs/vectors/net/announce.json");
    let vectors: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    let cases = vectors[section].as_object().unwrap().clone();
    assert!(!cases.is_empty(), "{section}");
    cases
}

/// A string or null of at most 512 characters.
fn advisory(value: Option<&Value>) -> Option<Option<&str>> {
    match value? {
        Value::Null => Some(None),
        Value::String(text) => (text.chars().count() <= 512).then_some(Some(text.as_str())),
        _ => None,
    }
}

/// The host, port and HTTP origin that a message advertises.
fn advertised(message: &Map<String, Value>) -> Option<(&str, u16, String)> {
    let host = message.get("host")?.as_str()?;
    let port = port(message.get("port"))?;
    let origin = format!("http://{host}:{port}");
    (!host.is_empty() && host.chars().count() <= 253).then_some((host, port, origin))
}

/// What a client reads in an announcement from `source`, or null.
fn read_announcement(text: &str, source: &str) -> Value {
    let read = || {
        let message = message(text.as_bytes(), ANNOUNCE_TYPE, MAX_SHORT_BYTES)?;
        let (host, port, origin) = advertised(&message)?;
        let name = advisory(message.get("name"))?;
        let id = id(message.get("id"))?;
        (host == source)
            .then(|| json!({"id": id, "host": host, "port": port, "name": name, "origin": origin}))
    };
    read().unwrap_or(Value::Null)
}

/// What a client reads in a reply, or null.
pub(crate) fn read_reply(text: &str) -> Value {
    let read = || {
        let message = message(text.as_bytes(), REPLY_TYPE, 16 * 1024)?;
        let (host, port, origin) = advertised(&message)?;
        let (url, name) = (
            advisory(message.get("url"))?,
            advisory(message.get("name"))?,
        );
        let mut read =
            json!({"host": host, "port": port, "url": url, "name": name, "origin": origin});
        if let Some(id) = id(message.get("id")) {
            read["id"] = id.into();
        }
        Some(read)
    };
    read().unwrap_or(Value::Null)
}

#[test]
fn every_announcement_of_the_vectors_is_read_as_they_say() {
    for (label, case) in vectors("announcements") {
        let (text, expected) = (case["text"].as_str().unwrap(), &case["expected"]);
        let source = case["from"].as_str().unwrap();
        assert_eq!(&read_announcement(text, source), expected, "{label}");
        if !expected.is_null() && label != "unknown field" {
            let written = announcement(
                expected["id"].as_str().unwrap(),
                expected["host"].as_str().unwrap(),
                port(expected.get("port")).unwrap(),
                expected["name"].as_str().unwrap_or_default(),
            );
            // A host always has a name to give.
            if !expected["name"].is_null() {
                assert_eq!(written.as_deref(), Some(text), "{label}");
            }
        }
    }
}

#[test]
fn every_trouble_message_of_the_vectors_is_read_as_they_say() {
    for (label, case) in vectors("trouble") {
        let read = trouble(case["text"].as_str().unwrap().as_bytes()).map_or(
            Value::Null,
            |read| json!({"id": read.id, "port": read.port, "code": read.code}),
        );
        assert_eq!(read, case["expected"], "{label}");
    }
}

#[test]
fn every_reply_of_the_vectors_is_read_as_they_say() {
    let cases = vectors("replies");
    for (label, case) in &cases {
        let text = case["text"].as_str().unwrap();
        assert_eq!(read_reply(text), case["expected"], "{label}");
    }
    for (label, id) in [
        ("without id", None),
        ("with id", Some(ID)),
        ("over 512 bytes without id", None),
        ("over 512 bytes with id", Some(ID)),
    ] {
        let expected = &cases[label]["expected"];
        let written = reply(
            expected["host"].as_str().unwrap(),
            port(expected.get("port")).unwrap(),
            expected["url"].as_str(),
            expected["name"].as_str(),
            id,
        );
        assert_eq!(
            Some(written.as_str()),
            cases[label]["text"].as_str(),
            "{label}"
        );
    }
}

#[test]
fn a_reply_is_what_the_dotnet_host_writes_with_the_id_after_it() {
    let name = "Q\"B\\S/<>&'+` \u{8}\t\n\u{c}\r\u{b}\u{1f}\u{7f} Caf\u{e9} \u{20ac}\u{1f3ae}";
    let url = "http://192.168.1.5:13337/?a=1&b='+'";
    let write = |id| reply("192.168.1.5", 13337, Some(url), Some(name), id);
    assert_eq!(write(None), DOTNET);
    let without_end = DOTNET.strip_suffix('}').unwrap();
    assert_eq!(write(Some(ID)), format!(r#"{without_end},"id":"{ID}"}}"#));
}

#[test]
fn a_long_name_is_cut_so_that_the_announcement_stays_under_512_bytes() {
    let name = format!("a\0{}", "\u{e9}".repeat(600));
    let written = announcement(ID, "192.168.1.5", 13337, &name).unwrap();
    assert!((510..512).contains(&written.len()), "{}", written.len());
    let read = read_announcement(&written, "192.168.1.5");
    assert!(
        read["name"].as_str().unwrap().starts_with("a\u{e9}"),
        "{read}"
    );
    assert_eq!(announcement(ID, &"h".repeat(600), 13337, "name"), None);
}

#[test]
fn only_the_probe_of_this_version_is_a_probe() {
    assert!(is_probe(r#"{"t":"couchcoop-discover","v":1}"#));
    assert!(is_probe(r#" {"v":1,"t":"couchcoop-discover","more":2} "#));
    for other in [
        "",
        "not json at all",
        "[1,2,3]",
        r#"{"t":"couchcoop-discover"}"#,
        r#"{"t":"couchcoop-discover","v":99}"#,
        r#"{"t":"couchcoop-discover","v":1.0}"#,
        r#"{"t":"couchcoop-discover","v":"1"}"#,
        r#"{"t":"something-else","v":1}"#,
        r#"{"t":"couchcoop-discover","v":1,}"#,
        r#"{"t":"couchcoop-host","v":1,"host":"127.0.0.1","port":13337}"#,
    ] {
        assert!(!is_probe(other), "{other}");
    }
}

#[test]
fn a_message_nests_at_most_16_deep() {
    let nested = |depth: usize| {
        format!(
            r#"{{"t":"{TROUBLE_TYPE}","v":1,"id":"{ID}","port":1,"code":"refused","x":{}{}}}"#,
            "[".repeat(depth),
            "]".repeat(depth)
        )
    };
    assert!(trouble(nested(15).as_bytes()).is_some());
    assert_eq!(trouble(nested(16).as_bytes()), None);
}
