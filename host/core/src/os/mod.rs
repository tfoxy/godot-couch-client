//! The adapters of this PC, as the facts that [`crate::address`] ranks.
//!
//! Each operating system's part reports what .NET's `NetworkInterface` reports there, because a
//! .NET mod's start log names these values. The rules that turn raw values into facts build on
//! every system under test; only the calls into the system are particular to one.

use crate::address::{Adapter, Virtual};

#[cfg(any(target_os = "linux", test))]
mod linux;
#[cfg(any(target_os = "macos", test))]
mod macos;
#[cfg(any(target_os = "linux", target_os = "macos"))]
mod unix;
#[cfg(any(windows, test))]
mod windows;

/// One `Adapter` per IPv4 address, in the order the system lists them.
pub(crate) fn adapters() -> Result<Vec<Adapter>, String> {
    #[cfg(target_os = "linux")]
    return linux::read();
    #[cfg(target_os = "macos")]
    return macos::read();
    #[cfg(windows)]
    return windows::read();
    #[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
    Err("the adapters cannot be listed on this system".into())
}

/// The system's own verdict first: `Some(false)` says that the adapter is not a physical one. The
/// description catches what that misses, such as a VPN driver that claims to be hardware.
fn classify(physical: Option<bool>, description: &str) -> Virtual {
    match physical {
        Some(false) => Virtual::Os,
        _ if names_virtual(description) => Virtual::Name,
        _ => Virtual::No,
    }
}

/// Generic words only, as whole words, so that "TAP-Windows Adapter V9" matches and
/// "Realtek ... Adapter" does not. Product names would be a list that every new VPN outdates.
fn names_virtual(description: &str) -> bool {
    let lower = description.to_lowercase();
    lower.contains("host-only")
        || lower
            .split(|c: char| !c.is_ascii_alphanumeric())
            .any(|word| ["virtual", "vpn", "tunnel", "loopback", "tap"].contains(&word))
}

/// `NetworkInterfaceType`'s values are the IANA interface types.
const ETHERNET: u32 = 6;
const LOOPBACK: u32 = 24;
const WIRELESS: u32 = 71;

/// The name of a `NetworkInterfaceType` value, or the number when .NET has no name for it.
fn type_name(value: u32) -> String {
    let name = match value {
        1 => "Unknown",
        ETHERNET => "Ethernet",
        9 => "TokenRing",
        15 => "Fddi",
        20 => "BasicIsdn",
        21 => "PrimaryIsdn",
        23 => "Ppp",
        LOOPBACK => "Loopback",
        26 => "Ethernet3Megabit",
        28 => "Slip",
        37 => "Atm",
        48 => "GenericModem",
        62 => "FastEthernetT",
        63 => "Isdn",
        69 => "FastEthernetFx",
        WIRELESS => "Wireless80211",
        94 => "AsymmetricDsl",
        95 => "RateAdaptDsl",
        96 => "SymmetricDsl",
        97 => "VeryHighSpeedDsl",
        114 => "IPOverAtm",
        117 => "GigabitEthernet",
        131 => "Tunnel",
        143 => "MultiRateSymmetricDsl",
        144 => "HighPerformanceSerialBus",
        237 => "Wman",
        243 => "Wwanpp",
        244 => "Wwanpp2",
        other => return other.to_string(),
    };
    name.into()
}

#[cfg(test)]
mod tests;
