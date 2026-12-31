//! `getifaddrs`, which Linux and macOS share.

use std::ffi::CStr;
use std::io;
use std::net::Ipv4Addr;

use super::{type_name, LOOPBACK};
use crate::address::{Adapter, Virtual};

pub(super) struct Interface {
    pub index: u32,
    pub name: String,
    pub up: bool,
    /// A `NetworkInterfaceType` value.
    pub kind: u32,
    /// Each with the length of its subnet's prefix.
    pub addresses: Vec<(Ipv4Addr, u8)>,
}

/// The interfaces in the order the system first lists them. `link_type` gives the type of an
/// interface, from its name and one of its addresses, when that address is its link-layer one.
pub(super) fn interfaces(
    link_type: impl Fn(&CStr, *const libc::sockaddr) -> Option<u32>,
) -> Result<Vec<Interface>, String> {
    let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
    // SAFETY: `list` receives a list that is freed below.
    if unsafe { libc::getifaddrs(&mut list) } != 0 {
        return Err(format!("getifaddrs: {}", io::Error::last_os_error()));
    }
    let mut interfaces: Vec<Interface> = Vec::new();
    let mut next = list;
    // SAFETY: each entry and its pointers stay valid until the list is freed.
    while let Some(entry) = unsafe { next.as_ref() } {
        next = entry.ifa_next;
        let raw = unsafe { CStr::from_ptr(entry.ifa_name) };
        // An address with a label of its own, such as `eth0:1`, has its interface's index.
        let index = unsafe { libc::if_nametoindex(entry.ifa_name) };
        let flags = entry.ifa_flags as libc::c_int;
        let at = match interfaces.iter().position(|i| i.index == index) {
            Some(at) => at,
            None => {
                let name = raw.to_string_lossy();
                let both = libc::IFF_UP | libc::IFF_RUNNING;
                interfaces.push(Interface {
                    index,
                    name: name.split(':').next().unwrap_or_default().to_owned(),
                    up: flags & both == both,
                    kind: if flags & libc::IFF_LOOPBACK != 0 {
                        LOOPBACK
                    } else {
                        1
                    },
                    addresses: Vec::new(),
                });
                interfaces.len() - 1
            }
        };
        let Some(address) = (unsafe { entry.ifa_addr.as_ref() }) else {
            continue;
        };
        if i32::from(address.sa_family) == libc::AF_INET {
            // SAFETY: an AF_INET address is a `sockaddr_in`.
            let inet = unsafe { &*entry.ifa_addr.cast::<libc::sockaddr_in>() };
            let octets = inet.sin_addr.s_addr.to_ne_bytes();
            // SAFETY: the netmask is null or one that `getifaddrs` gave with the address.
            let prefix = unsafe { prefix_length(entry.ifa_netmask) };
            interfaces[at]
                .addresses
                .push((Ipv4Addr::from(octets), prefix));
        } else if let Some(kind) = link_type(raw, entry.ifa_addr) {
            interfaces[at].kind = kind;
        }
    }
    unsafe { libc::freeifaddrs(list) };
    Ok(interfaces)
}

/// The leading one bits of an IPv4 netmask, or 0 without one.
///
/// # Safety
/// `mask` is null, or a socket address of at least the length it has: `sa_len` on macOS, which
/// cuts a netmask's trailing zeros off, and a whole `sockaddr_in` on Linux.
unsafe fn prefix_length(mask: *const libc::sockaddr) -> u8 {
    if mask.is_null() {
        return 0;
    }
    #[cfg(target_os = "macos")]
    let length = usize::from((*mask).sa_len);
    #[cfg(not(target_os = "macos"))]
    let length = std::mem::size_of::<libc::sockaddr_in>();
    let mut bytes = [0u8; 4];
    let start = std::mem::offset_of!(libc::sockaddr_in, sin_addr);
    for (at, byte) in (start..length).zip(&mut bytes) {
        *byte = *mask.cast::<u8>().add(at);
    }
    u32::from_be_bytes(bytes).leading_ones() as u8
}

/// The facts of every IPv4 address. .NET gives no prefix origin outside Windows, so it is `Other`.
pub(super) fn adapters(
    interfaces: Vec<Interface>,
    gateway: impl Fn(&Interface) -> bool,
    virtual_: impl Fn(&str) -> Virtual,
) -> Vec<Adapter> {
    let mut adapters = Vec::new();
    for interface in interfaces {
        if interface.addresses.is_empty() {
            continue;
        }
        let gateway = gateway(&interface);
        let virtual_ = virtual_(&interface.name);
        adapters.extend(
            interface
                .addresses
                .iter()
                .map(|&(address, prefix)| Adapter {
                    name: interface.name.clone(),
                    kind: type_name(interface.kind),
                    up: interface.up,
                    loopback: interface.kind == LOOPBACK,
                    address: address.into(),
                    origin: "Other".into(),
                    gateway,
                    virtual_,
                    prefix,
                    #[cfg(target_os = "linux")]
                    index: std::num::NonZeroU32::new(interface.index),
                    #[cfg(not(target_os = "linux"))]
                    index: None,
                }),
        );
    }
    adapters
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(target_os = "linux")]
    #[test]
    fn the_players_network_keeps_the_linux_interface_index() {
        let interface = |index, name: &str, ip| Interface {
            index,
            name: name.into(),
            up: true,
            kind: super::super::ETHERNET,
            addresses: vec![(Ipv4Addr::new(192, 168, ip, 2), 24)],
        };
        let cards = adapters(
            vec![interface(7, "eth0", 1), interface(19, "wlan0", 2)],
            |_| true,
            |_| Virtual::No,
        );
        let selected = crate::address::players_network(&cards, "192.168.2.2");
        assert_eq!(selected.map(|(_, index)| index.get()), Some(19));
        crate::firewall::linux::tests::check_zone(selected.unwrap().1);
    }

    #[test]
    fn a_netmask_gives_the_length_of_its_prefix() {
        // SAFETY: an all-zero `sockaddr_in` is valid.
        let mut mask: libc::sockaddr_in = unsafe { std::mem::zeroed() };
        #[cfg(target_os = "macos")]
        {
            mask.sin_len = std::mem::size_of::<libc::sockaddr_in>() as u8;
        }
        for (text, expected) in [("255.255.255.0", 24), ("255.255.240.0", 20), ("0.0.0.0", 0)] {
            let octets = text.parse::<Ipv4Addr>().unwrap().octets();
            mask.sin_addr.s_addr = u32::from_ne_bytes(octets);
            // SAFETY: the pointer is to a whole `sockaddr_in`.
            let length = unsafe { prefix_length(std::ptr::from_ref(&mask).cast()) };
            assert_eq!(length, expected, "{text}");
        }
        assert_eq!(unsafe { prefix_length(std::ptr::null()) }, 0);
    }
}
