//! macOS: `getifaddrs`, the interface media of a socket and the kernel's routing table.

use super::{ETHERNET, LOOPBACK};

/// The `NetworkInterfaceType` of a link-layer interface type (`IFT_*`), as .NET maps it. A bridge
/// counts as Ethernet. Wi-Fi also has the Ethernet type here, and its media tells it apart. A VPN's
/// `utun` is `IFT_OTHER`, which stays unknown.
fn hardware_type(interface: u8) -> u32 {
    match interface {
        6 | 209 => ETHERNET,
        24 => LOOPBACK,
        9 | 15 | 23 | 28 | 37 | 48 | 144 => interface.into(),
        _ => 1,
    }
}

/// Whether the current media word of an interface (`IFM_TYPE`) is IEEE 802.11.
fn wireless_media(current: i32) -> bool {
    current & 0xe0 == 0x80
}

/// The indexes of the interfaces that have an IPv4 default route through a gateway, from a
/// `NET_RT_DUMP` of the routing table: messages of a 92-byte `rt_msghdr` and socket addresses, the
/// destination first.
fn default_route_interfaces(dump: &[u8]) -> Vec<u16> {
    const HEADER: usize = 92;
    const RTF_GATEWAY: i32 = 0x2;
    const RTA_DST: i32 = 0x1;
    let two = |message: &[u8], at: usize| u16::from_ne_bytes([message[at], message[at + 1]]);
    let four = |message: &[u8], at: usize| {
        i32::from_ne_bytes([
            message[at],
            message[at + 1],
            message[at + 2],
            message[at + 3],
        ])
    };
    let mut interfaces = Vec::new();
    let mut rest = dump;
    while rest.len() >= HEADER {
        let length = usize::from(two(rest, 0));
        if length < HEADER || length > rest.len() {
            break;
        }
        let (message, next) = rest.split_at(length);
        rest = next;
        if four(message, 8) & RTF_GATEWAY == 0 || four(message, 12) & RTA_DST == 0 {
            continue;
        }
        // A `sockaddr_in` is its length, its family, a port and the address. A default route's
        // destination can be shorter than that, which means zeros.
        let destination = &message[HEADER..];
        let present = destination.first().map_or(0, |&length| usize::from(length));
        let address = destination.get(4..8.min(present)).unwrap_or_default();
        if address.iter().all(|&byte| byte == 0) {
            interfaces.push(two(message, 4));
        }
    }
    interfaces
}

#[cfg(target_os = "macos")]
pub(super) fn read() -> Result<Vec<crate::address::Adapter>, String> {
    use super::{classify, unix, WIRELESS};

    let interfaces = unix::interfaces(|name, address| {
        // SAFETY: an AF_LINK address is a `sockaddr_dl`.
        let kind = unsafe {
            (i32::from((*address).sa_family) == libc::AF_LINK)
                .then(|| hardware_type((*address.cast::<libc::sockaddr_dl>()).sdl_type))
        }?;
        if kind == ETHERNET && system::is_wireless(name) {
            return Some(WIRELESS);
        }
        Some(kind)
    })?;
    let routes = default_route_interfaces(&system::routes()?);
    Ok(unix::adapters(
        interfaces,
        |interface| routes.iter().any(|&i| u32::from(i) == interface.index),
        |name| classify(None, name),
    ))
}

#[cfg(target_os = "macos")]
mod system {
    use std::ffi::CStr;
    use std::io;

    /// `struct ifmediareq` of `net/if.h`, which packs to 4 bytes.
    #[repr(C, packed(4))]
    struct MediaRequest {
        name: [u8; 16],
        current: i32,
        mask: i32,
        status: i32,
        active: i32,
        count: i32,
        list: *mut i32,
    }
    const _: () = assert!(std::mem::size_of::<MediaRequest>() == 44);
    /// `_IOWR('i', 56, struct ifmediareq)`
    const SIOCGIFMEDIA: libc::c_ulong = 0xc02c_6938;

    pub(super) fn is_wireless(name: &CStr) -> bool {
        // SAFETY: an all-zero request is valid.
        let mut request: MediaRequest = unsafe { std::mem::zeroed() };
        let bytes = name.to_bytes();
        if bytes.len() >= request.name.len() {
            return false;
        }
        request.name[..bytes.len()].copy_from_slice(bytes);
        // SAFETY: the socket is closed below, and the request is the one this call takes.
        unsafe {
            let socket = libc::socket(libc::AF_INET, libc::SOCK_DGRAM, 0);
            if socket < 0 {
                return false;
            }
            let answered = libc::ioctl(socket, SIOCGIFMEDIA, &mut request) == 0;
            libc::close(socket);
            answered && super::wireless_media(request.current)
        }
    }

    /// The IPv4 routing table.
    pub(super) fn routes() -> Result<Vec<u8>, String> {
        let mut name = [
            libc::CTL_NET,
            libc::PF_ROUTE,
            0,
            libc::AF_INET,
            libc::NET_RT_DUMP,
            0,
        ];
        let failed = || format!("the routing table: {}", io::Error::last_os_error());
        // The table can grow between the two calls.
        for _ in 0..3 {
            let mut length = 0;
            // SAFETY: with no buffer, the call only gives the length.
            let status = unsafe {
                libc::sysctl(
                    name.as_mut_ptr(),
                    name.len() as libc::c_uint,
                    std::ptr::null_mut(),
                    &mut length,
                    std::ptr::null_mut(),
                    0,
                )
            };
            if status != 0 {
                return Err(failed());
            }
            length += length / 4 + 512;
            let mut table = vec![0; length];
            // SAFETY: the buffer has `length` writable bytes.
            let status = unsafe {
                libc::sysctl(
                    name.as_mut_ptr(),
                    name.len() as libc::c_uint,
                    table.as_mut_ptr().cast(),
                    &mut length,
                    std::ptr::null_mut(),
                    0,
                )
            };
            if status == 0 {
                table.truncate(length);
                return Ok(table);
            }
        }
        Err(failed())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One routing message with a destination of `length` bytes.
    fn route(index: u16, flags: i32, destination: [u8; 4], length: u8) -> Vec<u8> {
        let mut message = vec![0; 92 + 16];
        let size = message.len() as u16;
        message[..2].copy_from_slice(&size.to_ne_bytes());
        message[4..6].copy_from_slice(&index.to_ne_bytes());
        message[8..12].copy_from_slice(&flags.to_ne_bytes());
        // Destination and gateway are present.
        message[12..16].copy_from_slice(&3i32.to_ne_bytes());
        message[92] = length;
        message[93] = 2;
        message[96..100].copy_from_slice(&destination);
        message
    }

    #[test]
    fn a_gateway_is_a_default_route_of_the_interface() {
        let mut dump = route(4, 0x803, [0, 0, 0, 0], 16);
        // Through a gateway, but to one network only.
        dump.extend(route(5, 0x803, [10, 0, 0, 0], 16));
        // A default destination without a gateway.
        dump.extend(route(6, 0x801, [0, 0, 0, 0], 16));
        // A destination cut to nothing is the default one.
        dump.extend(route(7, 0x803, [9, 9, 9, 9], 0));
        dump.extend([1, 2, 3]);
        assert_eq!(default_route_interfaces(&dump), [4, 7]);
        assert!(default_route_interfaces(&[0; 92]).is_empty(), "no length");
    }

    #[test]
    fn wifi_is_told_from_ethernet_by_its_media() {
        assert!(wireless_media(0x80));
        assert!(wireless_media(0x0006_0086));
        assert!(!wireless_media(0x20), "Ethernet");
        assert_eq!(hardware_type(6), 6);
        assert_eq!(hardware_type(209), 6, "a bridge");
        assert_eq!(hardware_type(1), 1, "utun");
        assert_eq!(hardware_type(24), 24);
    }
}
