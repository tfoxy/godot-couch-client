//! Which IPv4 address of this PC a player's device should use: the order of the adapters, and the
//! join link that lists the next best ones.
//!
//! The rules take adapters as plain facts, so that they can be checked against topologies that no
//! test machine has. [`crate::os`] reads the facts of this PC.

use std::cmp::Reverse;
use std::net::{IpAddr, Ipv4Addr};
use std::num::NonZeroU32;

use serde_json::{json, Map, Value};

/// Why an adapter counts as virtual (a VPN tunnel, a VM's host-only network, a bridge), if it does.
/// Windows types most of these as Ethernet, so without this a VPN outranks the Wi-Fi that a device
/// is on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Virtual {
    No,
    /// The operating system says so.
    Os,
    /// The adapter's description names it.
    Name,
}

impl Virtual {
    fn text(self) -> &'static str {
        match self {
            Self::No => "",
            Self::Os => "os",
            Self::Name => "name",
        }
    }

    fn parse(text: &str) -> Option<Self> {
        [Self::No, Self::Os, Self::Name]
            .into_iter()
            .find(|value| value.text() == text)
    }
}

/// One address of one adapter.
#[derive(Clone, Debug)]
pub(crate) struct Adapter {
    pub name: String,
    /// The name that .NET's `NetworkInterfaceType` gives.
    pub kind: String,
    pub up: bool,
    pub loopback: bool,
    pub address: IpAddr,
    /// The name that .NET's `PrefixOrigin` gives.
    pub origin: String,
    /// The adapter has an IPv4 gateway other than 0.0.0.0.
    pub gateway: bool,
    pub virtual_: Virtual,
    /// The leading bits of the address that name its subnet, or 0 when the system did not say.
    pub prefix: u8,
    /// The Windows IPv4 interface index, when the system gives it.
    pub index: Option<NonZeroU32>,
}

impl Adapter {
    /// The facts of one member of `rank`'s `adapters`.
    pub(crate) fn parse(value: &Value) -> Option<Self> {
        let facts: &Map<String, Value> = value.as_object()?;
        let text = |name: &str| facts.get(name).and_then(Value::as_str);
        let flag = |name: &str| facts.get(name).and_then(Value::as_bool);
        Some(Self {
            name: text("name")?.to_owned(),
            kind: text("type")?.to_owned(),
            up: flag("up")?,
            loopback: flag("loopback")?,
            address: text("address")?.parse().ok()?,
            origin: text("origin")?.to_owned(),
            gateway: flag("gateway")?,
            virtual_: Virtual::parse(text("virtual")?)?,
            // Nothing that `rank` answers depends on it.
            prefix: 0,
            index: None,
        })
    }

    /// The address, when this is one that a device could reach: IPv4, on an adapter that is up and
    /// is not a loopback.
    fn eligible(&self) -> Option<Ipv4Addr> {
        let IpAddr::V4(address) = self.address else {
            return None;
        };
        let usable = self.up
            && !self.loopback
            && self.kind != "Loopback"
            && !address.is_loopback()
            && !address.is_unspecified();
        usable.then_some(address)
    }

    /// 2 for wired, 1 for Wi-Fi and 0 for the rest. A virtual adapter is "the rest" whatever type
    /// it reports.
    fn tier(&self) -> u32 {
        if self.virtual_ != Virtual::No {
            return 0;
        }
        match self.kind.as_str() {
            "Ethernet" | "Ethernet3Megabit" | "FastEthernetT" | "FastEthernetFx"
            | "GigabitEthernet" => 2,
            "Wireless80211" => 1,
            _ => 0,
        }
    }

    /// The rules packed into one number, the most significant first. Each weight is greater than
    /// the sum of those below it.
    fn score(&self, address: Ipv4Addr) -> u32 {
        u32::from(self.gateway) * 32
            + self.tier() * 8
            + u32::from(!penalised(address)) * 4
            + u32::from(address.is_private()) * 2
            + u32::from(self.origin == "Dhcp")
    }
}

/// Ranges that are never what a device on the sofa should be given: 100.64.0.0/10, which mesh VPNs
/// hand out; 169.254.0.0/16, a self-assigned address; and 172.17.0.0/16, Docker's default bridge.
fn penalised(address: Ipv4Addr) -> bool {
    let [first, second, ..] = address.octets();
    (first == 100 && (64..=127).contains(&second))
        || address.is_link_local()
        || (first == 172 && second == 17)
}

/// The eligible adapters, best first. Equal ones keep the order they came in.
fn ranked(adapters: &[Adapter]) -> Vec<(&Adapter, Ipv4Addr)> {
    let mut ranked: Vec<(&Adapter, Ipv4Addr)> = adapters
        .iter()
        .filter_map(|adapter| adapter.eligible().map(|address| (adapter, address)))
        .collect();
    ranked.sort_by_key(|(adapter, address)| Reverse(adapter.score(*address)));
    ranked
}

/// The offered address that players are given, and its Windows interface index. The configured
/// address wins when it is still offered; otherwise use the first address of `listing`.
pub(crate) fn players_network(adapters: &[Adapter], host: &str) -> Option<(Ipv4Addr, NonZeroU32)> {
    let offered = ranked(adapters);
    let configured = host.parse::<Ipv4Addr>().ok();
    let (adapter, address) = offered
        .iter()
        .find(|(_, address)| Some(*address) == configured)
        .or_else(|| offered.first())?;
    Some((*address, adapter.index?))
}

/// An adapter to announce on, at its best address.
pub(crate) struct Lan {
    pub adapter: String,
    pub address: Ipv4Addr,
    pub prefix: u8,
}

/// One entry for each real wired or Wi-Fi adapter with a private address, whose subnet is known
/// and has a broadcast address.
pub(crate) fn lans(adapters: &[Adapter]) -> Vec<Lan> {
    let mut lans: Vec<Lan> = Vec::new();
    for (adapter, address) in ranked(adapters) {
        if adapter.virtual_ == Virtual::No
            && adapter.tier() > 0
            && address.is_private()
            && (1..=30).contains(&adapter.prefix)
            && !lans.iter().any(|lan| lan.adapter == adapter.name)
        {
            lans.push(Lan {
                adapter: adapter.name.clone(),
                address,
                prefix: adapter.prefix,
            });
        }
    }
    lans
}

/// The `addresses` member of the answer to `addresses` and `rank`.
pub(crate) fn listing(adapters: &[Adapter]) -> Value {
    ranked(adapters)
        .into_iter()
        .map(|(adapter, address)| {
            json!({
                "address": address.to_string(),
                "adapter": adapter.name,
                "kind": match adapter.tier() {
                    2 => "ethernet",
                    1 => "wifi",
                    _ => "other",
                },
                "virtual": adapter.virtual_.text(),
                "gateway": adapter.gateway,
                "private": address.is_private(),
                "type": adapter.kind,
                "origin": adapter.origin,
                "score": adapter.score(address),
            })
        })
        .collect()
}

/// The link that opens the game at `front`, with up to three other private addresses of this PC,
/// best first, for a device that cannot reach the first one. `front` is an IP address or a host
/// name; anything that would change the shape of the link gives `None`.
pub(crate) fn join_link(front: &str, port: u16, adapters: &[Adapter]) -> Option<String> {
    let host = match front.parse::<IpAddr>() {
        Ok(IpAddr::V6(address)) => format!("[{address}]"),
        _ => {
            let breaks = |c: char| c.is_whitespace() || c.is_control() || ":/?#@[]%\\".contains(c);
            if front.is_empty() || front.contains(breaks) {
                return None;
            }
            front.to_owned()
        }
    };
    let front: Option<Ipv4Addr> = front.parse().ok();
    let mut others: Vec<Ipv4Addr> = Vec::new();
    for (adapter, address) in ranked(adapters) {
        if adapter.virtual_ == Virtual::No
            && address.is_private()
            && Some(address) != front
            && !others.contains(&address)
        {
            others.push(address);
            if others.len() == 3 {
                break;
            }
        }
    }
    let mut link = format!("http://{host}:{port}/");
    if !others.is_empty() {
        let list: Vec<String> = others.iter().map(Ipv4Addr::to_string).collect();
        link.push_str("#a=");
        link.push_str(&list.join(","));
    }
    Some(link)
}

#[cfg(test)]
mod tests;
