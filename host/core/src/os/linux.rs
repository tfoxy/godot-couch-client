//! Linux: `getifaddrs`, `/proc/net/route` and `/sys/class/net`.

use super::{ETHERNET, LOOPBACK, WIRELESS};

/// The `NetworkInterfaceType` of a link-layer hardware type (`ARPHRD_*`), as .NET maps it. A Wi-Fi
/// card in its normal mode has the Ethernet hardware type, so it counts as Ethernet here too.
fn hardware_type(hardware: u16) -> u32 {
    match hardware {
        1 | 2 => ETHERNET,
        4 => 9,
        19 => 37,
        256..=259 => 28,
        512 => 23,
        768 | 769 => 131,
        772 => LOOPBACK,
        774 => 15,
        801..=803 => WIRELESS,
        _ => 1,
    }
}

/// Whether a route of the interface in `/proc/net/route` names a gateway.
fn has_gateway(routes: &str, name: &str) -> bool {
    routes.lines().any(|line| {
        let mut columns = line.split_whitespace();
        columns.next() == Some(name)
            && columns
                .nth(1)
                .and_then(|gateway| u32::from_str_radix(gateway, 16).ok())
                .is_some_and(|gateway| gateway != 0)
    })
}

#[cfg(target_os = "linux")]
pub(super) fn read() -> Result<Vec<crate::address::Adapter>, String> {
    use std::path::Path;

    use super::{classify, unix};

    let interfaces = unix::interfaces(|_, address| {
        // SAFETY: an AF_PACKET address is a `sockaddr_ll`.
        unsafe {
            (i32::from((*address).sa_family) == libc::AF_PACKET)
                .then(|| hardware_type((*address.cast::<libc::sockaddr_ll>()).sll_hatype))
        }
    })?;
    let routes = std::fs::read_to_string("/proc/net/route").unwrap_or_default();
    Ok(unix::adapters(
        interfaces,
        |interface| has_gateway(&routes, &interface.name),
        |name| {
            // A card on a bus has a `device` link; bridges, tunnels and VPN taps do not.
            let node = Path::new("/sys/class/net").join(name);
            let physical = node.is_dir().then(|| node.join("device").is_dir());
            classify(physical, name)
        },
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hardware_types_are_the_ones_dotnet_reports() {
        let cases = [
            (1, 6),
            (772, 24),
            (65534, 1),
            (768, 131),
            (512, 23),
            (801, 71),
            (803, 71),
        ];
        for (hardware, expected) in cases {
            assert_eq!(hardware_type(hardware), expected, "ARPHRD {hardware}");
        }
    }

    #[test]
    fn a_gateway_is_a_route_of_the_interface_through_an_address() {
        let routes = "\
Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT
eth1\t00000000\t0100A8C0\t0003\t0\t0\t100\t00000000\t0\t0\t0
docker0\t000011AC\t00000000\t0001\t0\t0\t0\t0000FFFF\t0\t0\t0
eth1\t0000A8C0\t00000000\t0001\t0\t0\t100\t00FFFFFF\t0\t0\t0
";
        assert!(has_gateway(routes, "eth1"));
        assert!(!has_gateway(routes, "eth"), "a name is matched whole");
        assert!(!has_gateway(routes, "docker0"), "an on-link route");
        assert!(!has_gateway(routes, "wlan0"));
        assert!(!has_gateway("", "eth1"));
    }
}
