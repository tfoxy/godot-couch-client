use super::*;

#[test]
fn descriptions_name_virtual_adapters() {
    let virtual_ones = [
        "ZeroTier Virtual Port",
        "Radmin VPN Ethernet Adapter",
        "VirtualBox Host-Only Ethernet Adapter",
        "Hyper-V Virtual Ethernet Adapter",
        "TAP-Windows Adapter V9",
        "WireGuard Tunnel",
        "LogMeIn Hamachi Virtual Ethernet Adapter",
        "Microsoft KM-TEST Loopback Adapter",
    ];
    for description in virtual_ones {
        assert!(names_virtual(description), "{description}");
    }
    let real_ones = [
        "Intel(R) Wi-Fi 6 AX201 160MHz",
        "Realtek PCIe GbE Family Controller",
        "Red Hat VirtIO Ethernet Adapter",
        "Killer(R) Wi-Fi 6E AX1675x 160MHz Wireless Network Adapter (211NGW)",
        "eth0",
        "",
    ];
    for description in real_ones {
        assert!(!names_virtual(description), "{description}");
    }
}

#[test]
fn the_systems_verdict_comes_before_the_description() {
    let vpn = "Radmin VPN Ethernet Adapter";
    assert_eq!(classify(Some(false), vpn), Virtual::Os);
    assert_eq!(classify(Some(true), vpn), Virtual::Name);
    assert_eq!(classify(None, vpn), Virtual::Name);
    assert_eq!(classify(Some(true), "eth0"), Virtual::No);
    assert_eq!(classify(None, "eth0"), Virtual::No);
}

#[test]
fn interface_types_have_the_names_of_dotnet() {
    let names: Vec<String> = [1, 6, 23, 24, 53, 71, 117, 131, 243]
        .into_iter()
        .map(type_name)
        .collect();
    assert_eq!(
        names,
        [
            "Unknown",
            "Ethernet",
            "Ppp",
            "Loopback",
            "53",
            "Wireless80211",
            "GigabitEthernet",
            "Tunnel",
            "Wwanpp"
        ]
    );
}
