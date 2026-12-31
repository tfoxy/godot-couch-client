//! The requests of `couch_host_call`: an object with one member, which names the request.

use std::net::IpAddr;
use std::path::PathBuf;

use qrcodegen::{QrCode, QrCodeEcc};
use serde_json::{json, Deserializer, Map, Value};

use crate::address::{self, Adapter};
use crate::firewall::job::Work;
use crate::{os, E_REQUEST, E_TOO_LONG};

/// The most characters of a reply's `host`, and of its `url` and `name`, that a client reads.
const MAX_HOST: usize = 253;
const MAX_TEXT: usize = 512;

/// Whether a client would read `text`: at most `most` characters, and no NUL.
fn readable(text: &str, most: usize) -> bool {
    text.chars().count() <= most && !text.contains('\0')
}

/// What the mod says about its game.
#[derive(Debug, PartialEq)]
pub(crate) struct Facts {
    pub name: String,
    /// What a firewall rule is called: the game's title, or `name` without one.
    pub title: String,
    pub host: String,
    pub url: Option<String>,
    pub port: u16,
    pub udp_ports: Vec<u16>,
    pub executable: PathBuf,
    pub settings_dir: PathBuf,
    pub firewall: bool,
}

impl Facts {
    fn parse(value: &Value) -> Option<Self> {
        let facts = value.as_object()?;
        let text = |name: &str| facts.get(name).and_then(Value::as_str);
        let path = |name: &str| text(name).map(PathBuf::from).filter(|p| p.is_absolute());
        // The player may have chosen it, so it is cut to what a client reads, not refused.
        let cut =
            |text: &str| -> String { text.chars().filter(|&c| c != '\0').take(MAX_TEXT).collect() };
        let name = cut(text("name")?);
        let title = match facts.get("title") {
            None | Some(Value::Null) => String::new(),
            Some(title) => cut(title.as_str()?),
        };
        Some(Self {
            title: if title.trim().is_empty() {
                name.clone()
            } else {
                title
            },
            name,
            host: text("host")
                .filter(|host| !host.is_empty() && readable(host, MAX_HOST))?
                .to_owned(),
            url: match facts.get("url") {
                None | Some(Value::Null) => None,
                Some(url) => Some(
                    url.as_str()
                        .filter(|url| readable(url, MAX_TEXT))?
                        .to_owned(),
                ),
            },
            port: port(facts)?,
            udp_ports: match facts.get("udp_ports") {
                None => Vec::new(),
                Some(value) => {
                    let ports = value.as_array().filter(|ports| ports.len() <= 128)?;
                    ports.iter().map(port_number).collect::<Option<_>>()?
                }
            },
            executable: path("executable")?,
            settings_dir: path("settings_dir")?,
            firewall: facts.get("firewall").and_then(Value::as_bool)?,
        })
    }
}

/// The `port` member, from 1 to 65535.
fn port(object: &Map<String, Value>) -> Option<u16> {
    port_number(object.get("port")?)
}

fn port_number(value: &Value) -> Option<u16> {
    let port = value.as_u64()?;
    u16::try_from(port).ok().filter(|port| *port != 0)
}

/// The one member of the request's object. It is counted as written, because a map would keep
/// only the last of two members of one name.
fn sole_member(text: &str) -> Option<(String, Value)> {
    let space = [' ', '\t', '\n', '\r'];
    let rest = text.trim_start_matches(space).strip_prefix('{')?;
    let mut names = Deserializer::from_str(rest).into_iter::<String>();
    let name = names.next()?.ok()?;
    let rest = rest[names.byte_offset()..].trim_start_matches(space);
    let rest = rest.strip_prefix(':')?;
    let mut values = Deserializer::from_str(rest).into_iter::<Value>();
    let value = values.next()?.ok()?;
    let rest = rest[values.byte_offset()..].trim_start_matches(space);
    let rest = rest.strip_prefix('}')?;
    rest.trim_start_matches(space)
        .is_empty()
        .then_some((name, value))
}

pub(crate) enum Request {
    Addresses,
    Rank(Vec<Adapter>),
    JoinLink { address: String, port: u16 },
    Configure(Facts),
    Discovery(String),
    Announce(bool),
    Connected(IpAddr),
    Firewall(Work),
    State,
    Qr(String),
}

impl Request {
    pub(crate) fn parse(text: &str) -> Option<Self> {
        let (name, value) = sole_member(text)?;
        let value = &value;
        match name.as_str() {
            "addresses" => value.is_object().then_some(Self::Addresses),
            "rank" => value
                .get("adapters")?
                .as_array()?
                .iter()
                .map(Adapter::parse)
                .collect::<Option<_>>()
                .map(Self::Rank),
            "join_link" => {
                let value = value.as_object()?;
                Some(Self::JoinLink {
                    address: value.get("address")?.as_str()?.to_owned(),
                    port: port(value)?,
                })
            }
            "configure" => Facts::parse(value).map(Self::Configure),
            "discovery" => value
                .get("datagram")?
                .as_str()
                .map(|datagram| Self::Discovery(datagram.to_owned())),
            "announce" => value.as_bool().map(Self::Announce),
            "connected" => {
                let address = value.get("address")?.as_str()?;
                // A link-local IPv6 address carries its interface after `%`.
                let address = address
                    .split_once('%')
                    .map_or(address, |(address, _)| address);
                address.parse().ok().map(Self::Connected)
            }
            "firewall" => match value.as_str()? {
                "read" => Some(Self::Firewall(Work::Read)),
                "fix" => Some(Self::Firewall(Work::Fix)),
                _ => None,
            },
            "state" => value.is_object().then_some(Self::State),
            "qr" => value.as_str().map(|text| Self::Qr(text.to_owned())),
            _ => None,
        }
    }
}

/// The addresses of this PC, best first. When the system cannot list them, the list is empty and
/// `error` says why.
pub(crate) fn addresses() -> String {
    match os::adapters() {
        Ok(adapters) => rank(&adapters),
        Err(error) => json!({"addresses": [], "error": error}).to_string(),
    }
}

/// The given adapters, best first.
pub(crate) fn rank(adapters: &[Adapter]) -> String {
    json!({"addresses": address::listing(adapters)}).to_string()
}

/// `{"link": …}` to `front`, listing this PC's other addresses when the system gives them.
pub(crate) fn join_link(front: &str, port: u16) -> Result<String, i32> {
    let adapters = os::adapters().unwrap_or_default();
    let link = address::join_link(front, port, &adapters).ok_or(E_REQUEST)?;
    Ok(json!({"link": link}).to_string())
}

/// `{"size": n, "rows": [...]}`, one string of `0` and `1` (dark) per row of modules.
pub(crate) fn qr(text: &str) -> Result<String, i32> {
    let code = QrCode::encode_text(text, QrCodeEcc::Medium).map_err(|_| E_TOO_LONG)?;
    let size = code.size();
    let rows: Vec<String> = (0..size)
        .map(|y| {
            (0..size)
                .map(|x| if code.get_module(x, y) { '1' } else { '0' })
                .collect()
        })
        .collect();
    Ok(json!({"size": size, "rows": rows}).to_string())
}
