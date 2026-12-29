use std::path::Path;

use super::*;

/// A real, private adapter that is up.
fn lan(name: &str, address: &str) -> Adapter {
    Adapter {
        name: name.into(),
        kind: "Ethernet".into(),
        up: true,
        loopback: false,
        address: address.parse().unwrap(),
        origin: "Dhcp".into(),
        gateway: true,
        prefix: 24,
        index: NonZeroU32::new(7),
        virtual_: Virtual::No,
    }
}

#[test]
fn the_players_network_uses_the_offered_configured_address_or_the_first_ranked_address() {
    let mut wifi = lan("wifi", "192.168.1.5");
    wifi.kind = "Wireless80211".into();
    let mut vpn = lan("vpn", "100.64.0.1");
    vpn.virtual_ = Virtual::Os;
    vpn.index = NonZeroU32::new(19);
    let mut wired = lan("wired", "10.0.0.5");
    wired.index = NonZeroU32::new(42);
    let wanted = |adapter: &Adapter| Some((adapter.eligible().unwrap(), adapter.index.unwrap()));
    let adapters = [vpn.clone(), wifi.clone(), wired.clone()];
    for host in ["192.168.1.5", "100.64.0.1", "10.0.0.5"] {
        let adapter = adapters
            .iter()
            .find(|a| a.address.to_string() == host)
            .unwrap();
        assert_eq!(players_network(&adapters, host), wanted(adapter));
    }
    for host in ["192.168.1.99", "game.local", "::1", ""] {
        assert_eq!(players_network(&adapters, host), wanted(&wired), "{host}");
        assert_eq!(
            players_network(&[vpn.clone(), wired.clone()], host),
            wanted(&wired),
            "{host}"
        );
    }
    assert_eq!(
        players_network(std::slice::from_ref(&wifi), "game.local"),
        wanted(&wifi)
    );
    assert_eq!(players_network(&[], "192.168.1.5"), None);
    wired.up = false;
    assert_eq!(
        players_network(&[wired.clone(), wifi.clone()], "10.0.0.5"),
        wanted(&wifi)
    );
    assert_eq!(players_network(&[wired], "10.0.0.5"), None);
    let mut no_index = wifi;
    no_index.index = None;
    assert_eq!(players_network(&[no_index, vpn], "game.local"), None);
}

fn scan_link_inputs() -> Vec<String> {
    let path =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../docs/vectors/session/scan-links.json");
    let vectors: Value = serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap();
    vectors["cases"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|case| !case["result"].is_null())
        .filter_map(|case| case["input"].as_str().map(str::to_owned))
        .collect()
}

#[test]
fn one_adapter_gives_a_link_without_a_list() {
    let link = join_link("192.168.1.5", 13337, &[lan("eth0", "192.168.1.5")]).unwrap();
    assert_eq!(link, "http://192.168.1.5:13337/");
    assert!(scan_link_inputs().contains(&link));
    assert_eq!(
        join_link("192.168.1.5", 80, &[]).unwrap(),
        "http://192.168.1.5:80/"
    );
}

#[test]
fn two_adapters_give_a_link_that_the_client_reads() {
    let adapters = [lan("eth0", "192.168.1.5"), lan("eth1", "10.0.0.3")];
    let link = join_link("192.168.1.5", 13337, &adapters).unwrap();
    assert_eq!(link, "http://192.168.1.5:13337/#a=10.0.0.3");
    assert!(scan_link_inputs().contains(&link));
}

#[test]
fn five_adapters_give_the_three_best_others() {
    let mut fifth = lan("eth4", "10.0.0.5");
    fifth.gateway = false;
    let mut wifi = lan("wlan0", "172.16.0.4");
    wifi.kind = "Wireless80211".into();
    // Given worst first.
    let adapters = [
        fifth,
        wifi,
        lan("eth0", "192.168.1.5"),
        lan("eth1", "10.0.0.3"),
        lan("eth2", "192.168.7.9"),
    ];
    assert_eq!(
        join_link("192.168.1.5", 13337, &adapters).unwrap(),
        "http://192.168.1.5:13337/#a=10.0.0.3,192.168.7.9,172.16.0.4"
    );
}

#[test]
fn the_list_holds_only_other_private_addresses_of_real_adapters() {
    let mut bridge = lan("br0", "192.168.122.1");
    bridge.virtual_ = Virtual::Os;
    let mut vpn = lan("vpn0", "10.9.0.1");
    vpn.virtual_ = Virtual::Name;
    let mut down = lan("eth9", "10.9.0.2");
    down.up = false;
    let adapters = [
        bridge,
        vpn,
        down,
        lan("mesh", "100.64.0.9"),
        lan("public", "203.0.113.9"),
        lan("self", "169.254.1.2"),
        lan("eth0", "192.168.1.5"),
        lan("eth1", "10.0.0.3"),
        lan("eth1", "10.0.0.3"),
    ];
    assert_eq!(
        join_link("192.168.1.5", 13337, &adapters).unwrap(),
        "http://192.168.1.5:13337/#a=10.0.0.3"
    );
}

#[test]
fn an_address_in_front_from_another_range_still_has_the_list() {
    let adapters = [lan("eth0", "192.168.1.5")];
    let link = |front| join_link(front, 13337, &adapters).unwrap();
    assert_eq!(link("100.64.0.7"), "http://100.64.0.7:13337/#a=192.168.1.5");
    assert_eq!(
        link("some-pc.local"),
        "http://some-pc.local:13337/#a=192.168.1.5"
    );
    assert_eq!(link("fd00::1"), "http://[fd00::1]:13337/#a=192.168.1.5");
}

#[test]
fn a_front_that_would_change_the_link_is_refused() {
    let fronts = [
        "",
        "http://192.168.1.5",
        "192.168.1.5:80",
        "a b",
        "a/b",
        "a?b",
        "a#b",
        "user@host",
        "[fd00::1]",
        "a%20",
        "a\\b",
        "a\nb",
    ];
    for front in fronts {
        assert_eq!(join_link(front, 13337, &[]), None, "{front:?}");
    }
}

#[test]
fn rank_takes_every_fact_of_an_adapter() {
    let facts = json!({"name": "eth0", "type": "Ethernet", "up": true, "loopback": false,
        "address": "192.168.1.5", "origin": "Other", "gateway": true, "virtual": ""});
    assert!(Adapter::parse(&facts).is_some());
    for member in facts.as_object().unwrap().keys() {
        let mut without = facts.clone();
        without.as_object_mut().unwrap().remove(member);
        assert!(Adapter::parse(&without).is_none(), "without {member}");
    }
    for (member, value) in [("virtual", "desc"), ("address", "den.local")] {
        let mut wrong = facts.clone();
        wrong[member] = value.into();
        assert!(Adapter::parse(&wrong).is_none(), "{member} {value}");
    }
}
