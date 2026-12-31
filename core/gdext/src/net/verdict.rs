//! The evidence about one host and the verdict drawn from it. Nothing here touches the network:
//! `judge` is a pure function of the facts and the platform, replayed from
//! `docs/vectors/net/verdicts.json`.
use serde_json::{json, Map, Value};
use std::net::Ipv4Addr;

/// Without EHOSTUNREACH, a silent Linux or Android connect this long means that the address
/// was resolved: an absent neighbour is reported after about 3.1 s.
const SILENT_MACHINE_MS: u64 = 4000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Kind {
    Wifi,
    Ethernet,
    Mobile,
    Vpn,
    Other,
}

impl Kind {
    const NAMES: [(Kind, &'static str); 5] = [
        (Kind::Wifi, "wifi"),
        (Kind::Ethernet, "ethernet"),
        (Kind::Mobile, "mobile"),
        (Kind::Vpn, "vpn"),
        (Kind::Other, "other"),
    ];

    fn name(self) -> &'static str {
        Self::NAMES
            .iter()
            .find(|(kind, _)| *kind == self)
            .map_or("other", |(_, name)| name)
    }

    /// Classifies an interface by its name. Linux, Android and macOS use short device names,
    /// Windows friendly names.
    pub(super) fn of(name: &str) -> Kind {
        let lower = name.to_ascii_lowercase();
        // Android's IPv4-over-IPv6 interfaces carry the name of the link below them.
        let name = lower.strip_prefix("v4-").unwrap_or(&lower);
        let starts = |prefixes: &[&str]| prefixes.iter().any(|p| name.starts_with(p));
        let holds = |parts: &[&str]| parts.iter().any(|p| name.contains(p));
        if starts(&["tun", "tap", "wg", "ppp", "utun", "ipsec", "zt"])
            || holds(&[
                "vpn",
                "wireguard",
                "tailscale",
                "zerotier",
                "nordlynx",
                "anyconnect",
            ])
        {
            Kind::Vpn
        } else if starts(&["rmnet", "rev_rmnet", "ccmni", "wwan", "wwp", "pdp"])
            || holds(&["cellular", "mobile"])
        {
            Kind::Mobile
        } else if starts(&["wl", "swlan", "softap", "ap", "p2p"])
            || holds(&["wi-fi", "wifi", "wireless"])
        {
            Kind::Wifi
        } else if starts(&["eth", "en"]) {
            Kind::Ethernet
        } else {
            Kind::Other
        }
    }
}

#[derive(Clone, Debug)]
pub(super) struct Interface {
    pub name: String,
    pub address: Ipv4Addr,
    pub prefix: u8,
    pub kind: Kind,
}

impl Interface {
    fn contains(&self, host: Ipv4Addr) -> bool {
        if !(1..=32).contains(&self.prefix) {
            return false;
        }
        let mask = u32::MAX << (32 - u32::from(self.prefix));
        u32::from(self.address) & mask == u32::from(host) & mask
    }
}

/// Whether `host` is a neighbour on a local link. Tunnels and mobile data do not resolve
/// neighbours. When the route's source address is an interface's, only that interface counts.
/// `None` when the interfaces could not be listed.
pub(super) fn on_link(
    host: Ipv4Addr,
    interfaces: Option<&[Interface]>,
    source: Option<Ipv4Addr>,
) -> Option<bool> {
    if host.is_loopback() {
        return Some(true);
    }
    let interfaces = interfaces?;
    let local = |i: &Interface| !matches!(i.kind, Kind::Vpn | Kind::Mobile);
    let routed = interfaces.iter().find(|i| Some(i.address) == source);
    Some(interfaces.iter().any(|i| {
        routed.is_none_or(|route| local(route) && i.name == route.name)
            && local(i)
            && i.contains(host)
    }))
}

/// Whether `host` is outside every subnet of this device, tunnels and mobile data included.
/// False when the interfaces could not be listed.
pub(super) fn outside_every_subnet(host: Ipv4Addr, interfaces: Option<&[Interface]>) -> bool {
    !host.is_loopback() && interfaces.is_some_and(|list| !list.iter().any(|i| i.contains(host)))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Tcp {
    Ok,
    Refused,
    Unreachable,
    NetUnreachable,
    Timeout,
    Denied,
    Error,
}

impl Tcp {
    const NAMES: [(Tcp, &'static str); 7] = [
        (Tcp::Ok, "ok"),
        (Tcp::Refused, "refused"),
        (Tcp::Unreachable, "unreachable"),
        (Tcp::NetUnreachable, "net_unreachable"),
        (Tcp::Timeout, "timeout"),
        (Tcp::Denied, "denied"),
        (Tcp::Error, "error"),
    ];

    fn name(self) -> &'static str {
        Self::NAMES
            .iter()
            .find(|(tcp, _)| *tcp == self)
            .map_or("error", |(_, name)| name)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Ping {
    Answer,
    NoAnswer,
    NotMeasured,
}

impl Ping {
    const NAMES: [(Ping, &'static str); 3] = [
        (Ping::Answer, "answer"),
        (Ping::NoAnswer, "no_answer"),
        (Ping::NotMeasured, "not_measured"),
    ];

    fn name(self) -> &'static str {
        Self::NAMES
            .iter()
            .find(|(ping, _)| *ping == self)
            .map_or("not_measured", |(_, name)| name)
    }
}

/// One valid discovery reply from the host.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(super) struct Reply {
    pub host: String,
    pub port: u16,
    pub name: Option<String>,
    pub url: Option<String>,
}

#[derive(Clone, Debug)]
pub(super) struct Facts {
    pub host: Ipv4Addr,
    pub port: u16,
    pub interfaces: Option<Vec<Interface>>,
    pub source: Option<Ipv4Addr>,
    pub on_link: Option<bool>,
    pub tcp: Tcp,
    pub tcp_ms: u64,
    pub discovery: Vec<Reply>,
    pub ping: Ping,
    pub ping_ms: Option<u64>,
}

impl Facts {
    pub(super) fn to_json(&self) -> Value {
        let interfaces = self.interfaces.as_ref().map(|list| {
            list.iter()
                .map(|i| {
                    json!({"name": i.name, "address": i.address.to_string(),
                        "prefix": i.prefix, "kind": i.kind.name()})
                })
                .collect::<Vec<_>>()
        });
        let discovery: Vec<_> = self
            .discovery
            .iter()
            .map(|r| json!({"host": r.host, "port": r.port, "name": r.name, "url": r.url}))
            .collect();
        json!({
            "host": self.host.to_string(),
            "port": self.port,
            "interfaces": interfaces,
            "source": self.source.map(|a| a.to_string()),
            "onLink": self.on_link,
            "tcp": {"result": self.tcp.name(), "ms": self.tcp_ms},
            "discovery": discovery,
            "ping": {"result": self.ping.name(), "ms": self.ping_ms},
        })
    }

    #[cfg(test)]
    fn from_json(value: &Value) -> Self {
        let text = |v: &Value| v.as_str().expect("string").to_owned();
        let address = |v: &Value| text(v).parse::<Ipv4Addr>().expect("IPv4");
        let number = |v: &Value| v.as_u64().expect("number");
        let interfaces = value["interfaces"].as_array().map(|list| {
            list.iter()
                .map(|i| {
                    let kind = Kind::NAMES.iter().find(|(_, n)| i["kind"] == *n);
                    Interface {
                        name: text(&i["name"]),
                        address: address(&i["address"]),
                        prefix: number(&i["prefix"]) as u8,
                        kind: kind.expect("kind").0,
                    }
                })
                .collect()
        });
        let tcp = Tcp::NAMES
            .iter()
            .find(|(_, n)| value["tcp"]["result"] == *n);
        let ping = Ping::NAMES
            .iter()
            .find(|(_, n)| value["ping"]["result"] == *n);
        Self {
            host: address(&value["host"]),
            port: number(&value["port"]) as u16,
            interfaces,
            source: value["source"].as_str().map(|_| address(&value["source"])),
            on_link: value["onLink"].as_bool(),
            tcp: tcp.expect("tcp result").0,
            tcp_ms: number(&value["tcp"]["ms"]),
            discovery: value["discovery"]
                .as_array()
                .expect("discovery")
                .iter()
                .map(|r| Reply {
                    host: text(&r["host"]),
                    port: number(&r["port"]) as u16,
                    name: r["name"].as_str().map(str::to_owned),
                    url: r["url"].as_str().map(str::to_owned),
                })
                .collect(),
            ping: ping.expect("ping result").0,
            ping_ms: value["ping"]["ms"].as_u64(),
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub(super) struct Verdict {
    pub code: &'static str,
    pub certain: bool,
    /// The advertised port, for `other_port`.
    pub port: Option<u16>,
    /// How a `blocked` machine is known to be there: `answer` or `likely`.
    pub machine_seen: Option<&'static str>,
}

impl Verdict {
    fn new(code: &'static str, certain: bool) -> Self {
        Self {
            code,
            certain,
            port: None,
            machine_seen: None,
        }
    }

    /// `{verdict, certain, facts}`, with `port` or `machineSeen` where the code has one.
    pub(super) fn report(&self, facts: &Facts) -> Value {
        let mut out = Map::new();
        out.insert("verdict".into(), self.code.into());
        out.insert("certain".into(), self.certain.into());
        if let Some(port) = self.port {
            out.insert("port".into(), port.into());
        }
        if let Some(seen) = self.machine_seen {
            out.insert("machineSeen".into(), seen.into());
        }
        out.insert("facts".into(), facts.to_json());
        Value::Object(out)
    }
}

/// 100.64.0.0/10, which VPNs such as Tailscale hand out. Such a host need not be on this
/// device's network, so its silence says nothing about Wi-Fi or mobile data.
fn shared_space(host: Ipv4Addr) -> bool {
    let [first, second, ..] = host.octets();
    first == 100 && (64..128).contains(&second)
}

/// `platform` is the client's operating system as `std::env::consts::OS` names it.
pub(super) fn judge(facts: &Facts, platform: &str) -> Verdict {
    match facts.tcp {
        Tcp::Ok => return Verdict::new("reachable", true),
        Tcp::Denied => return Verdict::new("os_denied", true),
        _ => {}
    }
    // A host that answers on another port proves that the network works.
    let other = facts
        .discovery
        .iter()
        .map(|reply| reply.port)
        .filter(|port| *port != facts.port)
        .min();
    if let Some(port) = other {
        return Verdict {
            port: Some(port),
            ..Verdict::new("other_port", true)
        };
    }
    let only_mobile = facts
        .interfaces
        .as_ref()
        .is_some_and(|list| list.iter().all(|i| i.kind == Kind::Mobile));
    if only_mobile && !facts.host.is_loopback() && !shared_space(facts.host) {
        return Verdict::new("no_network", true);
    }
    if facts.tcp == Tcp::Refused {
        return Verdict::new("not_listening", true);
    }
    let answered = !facts.discovery.is_empty() || facts.ping == Ping::Answer;
    match (facts.on_link, facts.tcp) {
        (Some(true), Tcp::Unreachable) if !answered => Verdict::new("nothing_there", false),
        (Some(true), Tcp::Timeout) => {
            let seen = if answered {
                "answer"
            } else if matches!(platform, "linux" | "android") && facts.tcp_ms >= SILENT_MACHINE_MS {
                "likely"
            } else {
                return Verdict::new("unknown", false);
            };
            Verdict {
                machine_seen: Some(seen),
                ..Verdict::new("blocked", false)
            }
        }
        (Some(false), Tcp::Timeout | Tcp::Unreachable | Tcp::NetUnreachable) if !answered => {
            if taken_by_vpn(facts) {
                Verdict::new("vpn", false)
            } else if shared_space(facts.host) {
                Verdict::new("unknown", false)
            } else {
                Verdict::new("other_network", false)
            }
        }
        _ => Verdict::new("unknown", false),
    }
}

/// True when a Wi-Fi or cable subnet holds the host and the route to it leaves through a VPN
/// all the same. A VPN that the route does not use, or one towards a host that no local
/// subnet holds, explains nothing: the two are then on different networks.
fn taken_by_vpn(facts: &Facts) -> bool {
    let interfaces = facts.interfaces.as_deref().unwrap_or_default();
    interfaces
        .iter()
        .any(|i| i.kind == Kind::Vpn && Some(i.address) == facts.source)
        && interfaces
            .iter()
            .any(|i| matches!(i.kind, Kind::Wifi | Kind::Ethernet) && i.contains(facts.host))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    const VECTORS: &str = include_str!("../../../../docs/vectors/net/verdicts.json");

    #[test]
    fn vectors() {
        let cases: Map<String, Value> = serde_json::from_str(VECTORS).unwrap();
        let mut codes = BTreeSet::new();
        let mut failures = Vec::new();
        for (name, case) in &cases {
            let facts = Facts::from_json(&case["facts"]);
            assert_eq!(facts.to_json(), case["facts"], "{name}: facts round trip");
            assert_eq!(
                facts.on_link,
                on_link(facts.host, facts.interfaces.as_deref(), facts.source),
                "{name}: onLink"
            );
            let platform = case["platform"].as_str().unwrap();
            let mut actual = judge(&facts, platform).report(&facts);
            actual.as_object_mut().unwrap().remove("facts");
            if actual != case["expected"] {
                failures.push(format!("{name}: {actual} != {}", case["expected"]));
            }
            codes.insert(case["expected"]["verdict"].as_str().unwrap().to_owned());
        }
        assert!(failures.is_empty(), "{}", failures.join("\n"));
        let every = [
            "blocked",
            "no_network",
            "not_listening",
            "nothing_there",
            "os_denied",
            "other_network",
            "other_port",
            "reachable",
            "unknown",
            "vpn",
        ];
        assert_eq!(codes, every.iter().map(|s| s.to_string()).collect());
        println!("verdict vectors: {} cases", cases.len());
    }

    #[test]
    fn interface_kinds() {
        for (kind, names) in [
            (Kind::Wifi, "wlan0 wlp3s0 wlo1 swlan0 ap0 Wi-Fi v4-wlan0"),
            (Kind::Ethernet, "eth0 enp5s0 eno1 en0 Ethernet"),
            (
                Kind::Mobile,
                "rmnet_data0 v4-rmnet_data1 ccmni0 wwan0 Cellular",
            ),
            (
                Kind::Vpn,
                "tun0 wg0 ppp0 utun3 ipsec0 Tailscale ztabc123 ProtonVPN",
            ),
            (Kind::Other, "docker0 virbr0 veth1a br-9f3c dummy0"),
        ] {
            for name in names.split(' ') {
                assert_eq!(Kind::of(name), kind, "{name}");
            }
        }
    }
}
