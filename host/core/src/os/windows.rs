//! Windows: `GetAdaptersAddresses`, and `GetIfEntry2` for what kind of hardware an adapter is.

/// Whether `MIB_IF_ROW2` describes a physical adapter, from its `InterfaceAndOperStatusFlags`
/// (bit 0 is hardware interface, bit 2 is connector present) and its `PhysicalMediumType`. A real
/// card has both bits and a medium: 802.3 is 14, native 802.11 is 9. Windows' own loopback test
/// adapter claims both bits and reports no medium.
fn physical(flags: u8, medium: i32) -> bool {
    flags & 0b101 == 0b101 && medium != 0
}

/// `ERROR_BUFFER_OVERFLOW` and `ERROR_NO_DATA` of winerror.h.
const BUFFER_OVERFLOW: u32 = 111;
const NO_DATA: u32 = 232;

/// What the status of `GetAdaptersAddresses` says.
#[derive(Debug, PartialEq)]
enum Reading {
    Filled,
    /// The buffer is too small for the list.
    Grow,
    /// The system has no adapter to list.
    Empty,
    Failed,
}

fn reading(status: u32) -> Reading {
    match status {
        0 => Reading::Filled,
        BUFFER_OVERFLOW => Reading::Grow,
        NO_DATA => Reading::Empty,
        _ => Reading::Failed,
    }
}

/// The name that .NET's `PrefixOrigin` gives an `NL_PREFIX_ORIGIN` value, or the number.
fn origin_name(origin: i32) -> String {
    let name = match origin {
        0 => "Other",
        1 => "Manual",
        2 => "WellKnown",
        3 => "Dhcp",
        4 => "RouterAdvertisement",
        other => return other.to_string(),
    };
    name.into()
}

#[cfg(windows)]
pub(super) use read::read;

#[cfg(windows)]
mod read {
    use std::mem::{offset_of, size_of};
    use std::net::Ipv4Addr;
    use std::num::NonZeroU32;

    use windows_sys::Win32::Foundation::{ERROR_BUFFER_OVERFLOW, ERROR_NO_DATA};
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        GetAdaptersAddresses, GetIfEntry2, GAA_FLAG_INCLUDE_GATEWAYS, IP_ADAPTER_ADDRESSES_LH,
        MIB_IF_ROW2,
    };
    use windows_sys::Win32::Networking::WinSock::{
        AF_INET, AF_UNSPEC, SOCKADDR_IN, SOCKET_ADDRESS,
    };

    use super::super::{classify, type_name, LOOPBACK};
    use super::{origin_name, physical, reading, Reading, BUFFER_OVERFLOW, NO_DATA};
    use crate::address::Adapter;

    // A wrong layout would read another field as the flags and silently demote, or keep, every
    // adapter. These are the x64 offsets of netioapi.h.
    const _: () = {
        assert!(size_of::<MIB_IF_ROW2>() == 1352);
        assert!(offset_of!(MIB_IF_ROW2, PhysicalMediumType) == 1140);
        assert!(offset_of!(MIB_IF_ROW2, InterfaceAndOperStatusFlags) == 1152);
        assert!(BUFFER_OVERFLOW == ERROR_BUFFER_OVERFLOW && NO_DATA == ERROR_NO_DATA);
    };

    pub(in super::super) fn read() -> Result<Vec<Adapter>, String> {
        // Aligned for the structures; it grows to what the call asks for.
        let mut buffer = vec![0u64; 2048];
        loop {
            let mut size = u32::try_from(buffer.len() * 8).map_err(|_| "too many adapters")?;
            // SAFETY: the buffer has `size` writable bytes.
            let status = unsafe {
                GetAdaptersAddresses(
                    u32::from(AF_UNSPEC),
                    GAA_FLAG_INCLUDE_GATEWAYS,
                    std::ptr::null(),
                    buffer.as_mut_ptr().cast(),
                    &mut size,
                )
            };
            match reading(status) {
                Reading::Filled => break,
                Reading::Grow => buffer.resize((size as usize).div_ceil(8), 0),
                Reading::Empty => return Ok(Vec::new()),
                Reading::Failed => return Err(format!("GetAdaptersAddresses: error {status}")),
            }
        }
        let mut adapters = Vec::new();
        let mut next = buffer.as_ptr().cast::<IP_ADAPTER_ADDRESSES_LH>();
        // SAFETY: the call filled a linked list that lives in the buffer.
        while let Some(adapter) = unsafe { next.as_ref() } {
            next = adapter.Next;
            collect(adapter, &mut adapters);
        }
        Ok(adapters)
    }

    /// The IPv4 address of a socket address.
    fn ipv4(address: &SOCKET_ADDRESS) -> Option<Ipv4Addr> {
        // SAFETY: the address is null or a socket address of the family it names.
        unsafe {
            let family = address.lpSockaddr.as_ref()?.sa_family;
            (family == AF_INET).then(|| {
                let inet = &*address.lpSockaddr.cast::<SOCKADDR_IN>();
                Ipv4Addr::from(inet.sin_addr.S_un.S_addr.to_ne_bytes())
            })
        }
    }

    /// A NUL-terminated UTF-16 text, or nothing.
    fn wide(text: *const u16) -> String {
        if text.is_null() {
            return String::new();
        }
        // SAFETY: the text ends with a NUL.
        unsafe {
            let length = (0..).take_while(|&i| *text.add(i) != 0).count();
            String::from_utf16_lossy(std::slice::from_raw_parts(text, length))
        }
    }

    /// `None` when the system gives no verdict.
    fn hardware_is_physical(index: u32) -> Option<bool> {
        // SAFETY: an all-zero row is valid, and the call reads its index.
        unsafe {
            let mut row: MIB_IF_ROW2 = std::mem::zeroed();
            row.InterfaceIndex = index;
            (index != 0 && GetIfEntry2(&mut row) == 0).then(|| {
                physical(
                    row.InterfaceAndOperStatusFlags._bitfield,
                    row.PhysicalMediumType,
                )
            })
        }
    }

    fn collect(adapter: &IP_ADAPTER_ADDRESSES_LH, adapters: &mut Vec<Adapter>) {
        let mut gateway = false;
        let mut next = adapter.FirstGatewayAddress;
        // SAFETY: the lists of an adapter live as long as it does.
        while let Some(entry) = unsafe { next.as_ref() } {
            next = entry.Next;
            // Windows lists 0.0.0.0 on some adapters that have no gateway.
            gateway |= ipv4(&entry.Address).is_some_and(|address| !address.is_unspecified());
        }
        let mut verdict = None;
        let mut next = adapter.FirstUnicastAddress;
        // SAFETY: as above.
        while let Some(entry) = unsafe { next.as_ref() } {
            next = entry.Next;
            let Some(address) = ipv4(&entry.Address) else {
                continue;
            };
            // SAFETY: the union's structure holds the interface index.
            let index = unsafe { adapter.Anonymous1.Anonymous.IfIndex };
            let virtual_ = *verdict.get_or_insert_with(|| {
                classify(hardware_is_physical(index), &wide(adapter.Description))
            });
            adapters.push(Adapter {
                name: wide(adapter.FriendlyName),
                kind: type_name(adapter.IfType),
                // IfOperStatusUp
                up: adapter.OperStatus == 1,
                loopback: adapter.IfType == LOOPBACK,
                address: address.into(),
                origin: origin_name(entry.PrefixOrigin),
                gateway,
                virtual_,
                prefix: entry.OnLinkPrefixLength,
                index: NonZeroU32::new(index),
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_physical_adapter_has_hardware_a_connector_and_a_medium() {
        let (ethernet, wifi, unspecified) = (14, 9, 0);
        assert!(physical(0b0000_0101, ethernet));
        assert!(physical(0b0000_0101, wifi));
        assert!(!physical(0b0000_0001, ethernet), "no connector");
        assert!(!physical(0b0000_0100, ethernet), "no hardware");
        // The shape of the KM-TEST loopback adapter, measured on Windows 11.
        assert!(!physical(0b0000_0101, unspecified), "no medium");
    }

    #[test]
    fn only_a_system_without_adapters_gives_an_empty_list() {
        assert_eq!(reading(0), Reading::Filled);
        assert_eq!(reading(111), Reading::Grow);
        assert_eq!(reading(232), Reading::Empty);
        // `ERROR_INVALID_PARAMETER`
        assert_eq!(reading(87), Reading::Failed);
    }

    #[test]
    fn prefix_origins_have_the_names_of_dotnet() {
        let names: Vec<String> = [0, 1, 2, 3, 4, 16].into_iter().map(origin_name).collect();
        assert_eq!(
            names,
            [
                "Other",
                "Manual",
                "WellKnown",
                "Dhcp",
                "RouterAdvertisement",
                "16"
            ]
        );
    }
}
