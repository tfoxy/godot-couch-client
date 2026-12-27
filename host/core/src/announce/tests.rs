use serde_json::{json, Value};

use super::fake::{adapter, FakeNet};
use super::*;
use crate::address::Virtual;

const ID: &str = "0123456789abcdef0123456789abcdef";
const PC: &str = "192.168.1.5";
const OTHER_PC: &str = "10.0.0.3";
const PHONE: &str = "192.168.1.9";

fn ip(text: &str) -> Ipv4Addr {
    text.parse().unwrap()
}

fn game() -> Game {
    Game {
        id: ID.into(),
        port: 13337,
        name: "Living room".into(),
    }
}

fn trouble(id: &str, port: u16, code: &str) -> String {
    json!({"t": "couchcoop-trouble", "v": 1, "id": id, "port": port, "code": code}).to_string()
}

/// An announcer on a fake network, with a clock that the test moves.
struct Bench {
    net: FakeNet,
    announcer: Announcer,
    now: Instant,
}

impl Bench {
    fn new(adapters: Vec<Adapter>) -> Self {
        let net = FakeNet::default();
        net.wire().adapters = adapters;
        Self {
            net,
            announcer: Announcer::new(),
            now: Instant::now(),
        }
    }

    /// Announcing on one adapter, after its first announcement.
    fn started() -> Self {
        let mut bench = Self::new(vec![adapter("eth0", PC)]);
        bench.start();
        bench
    }

    fn start(&mut self) {
        self.announcer.set_game(Some(game()));
        self.announcer.set_announcing(true);
        self.step();
    }

    /// What the host's thread does at one wake.
    fn step(&mut self) -> bool {
        if self.announcer.wants_adapters(self.now) {
            let adapters = self.net.adapters();
            self.announcer.set_adapters(self.now, adapters, &self.net);
        }
        self.announcer.tick(self.now)
    }

    fn after(&mut self, milliseconds: u64) -> bool {
        self.now += Duration::from_millis(milliseconds);
        self.step()
    }

    /// Delivers a trouble message of ours from `source` to the adapter at [`PC`].
    fn hear(&mut self, source: &str, code: &str) {
        self.net.put(PC, source, trouble(ID, 13337, code));
    }

    fn rows(&self) -> Vec<(String, &'static str, u64)> {
        self.announcer
            .rows(self.now)
            .into_iter()
            .map(|(address, code, age)| (address.to_string(), code, age))
            .collect()
    }

    fn addresses(&self) -> Vec<String> {
        self.rows().into_iter().map(|row| row.0).collect()
    }

    fn open(&self) -> Vec<Ipv4Addr> {
        let mut open = self.net.wire().open.clone();
        open.sort();
        open
    }

    /// A device at `address` got in, now.
    fn connected(&mut self, address: &str) -> bool {
        self.announcer.connected(self.now, address.parse().unwrap())
    }

    /// What was sent since the last call, as (from, to).
    fn sent(&self) -> Vec<(String, String)> {
        std::mem::take(&mut self.net.wire().sent)
            .into_iter()
            .map(|(from, to, _)| (from.to_string(), to.to_string()))
            .collect()
    }
}

fn pairs(expected: &[(&str, &str)]) -> Vec<(String, String)> {
    expected
        .iter()
        .map(|&(from, to)| (from.to_owned(), to.to_owned()))
        .collect()
}

#[test]
fn a_start_announces_every_two_seconds_to_both_broadcast_addresses() {
    let mut bench = Bench::new(vec![adapter("eth0", PC), adapter("wlan0", OTHER_PC)]);
    bench.start();
    assert_eq!(bench.open(), [ip(OTHER_PC), ip(PC)]);
    let wire = bench.net.wire().sent.clone();
    let expected = json!({"t": "couchcoop-announce", "v": 1, "id": ID, "host": PC, "port": 13337,
        "name": "Living room"});
    let (_, _, text) = wire.iter().find(|(from, _, _)| *from == ip(PC)).unwrap();
    assert_eq!(serde_json::from_str::<Value>(text).unwrap(), expected);
    assert!(text.starts_with(r#"{"t":"couchcoop-announce","v":1,"id":""#));
    // Each adapter names its own address, which is what a client checks.
    assert!(wire
        .iter()
        .all(|(from, _, text)| text.contains(&format!(r#""host":"{from}""#))));
    let both = pairs(&[
        (PC, "255.255.255.255:13336"),
        (PC, "192.168.1.255:13336"),
        (OTHER_PC, "255.255.255.255:13336"),
        (OTHER_PC, "10.0.0.255:13336"),
    ]);
    assert_eq!(bench.sent(), both);
    bench.after(1999);
    assert_eq!(bench.sent(), []);
    bench.after(1);
    assert_eq!(bench.sent(), both);
}

#[test]
fn only_real_wired_and_wifi_adapters_with_a_private_address_get_a_socket() {
    let changed = |name: &str, address: &str, change: &dyn Fn(&mut Adapter)| {
        let mut adapter = adapter(name, address);
        change(&mut adapter);
        adapter
    };
    let mut bench = Bench::new(vec![
        adapter("eth0", PC),
        changed("wifi", "192.168.2.5", &|a| a.kind = "Wireless80211".into()),
        changed("vpn", "10.8.0.2", &|a| a.virtual_ = Virtual::Name),
        changed("bridge", "172.17.0.1", &|a| a.virtual_ = Virtual::Os),
        changed("modem", "10.64.0.2", &|a| a.kind = "Wwanpp".into()),
        changed("down", "192.168.3.5", &|a| a.up = false),
        changed("lo", "127.0.0.1", &|a| a.loopback = true),
        adapter("public", "203.0.113.5"),
        adapter("self-assigned", "169.254.3.4"),
        changed("no mask", "192.168.4.5", &|a| a.prefix = 0),
        changed("point to point", "192.168.5.5", &|a| a.prefix = 32),
        // A second address of an adapter gets no socket of its own.
        adapter("eth0", "192.168.6.5"),
    ]);
    bench.start();
    assert_eq!(bench.open(), [ip(PC), ip("192.168.2.5")]);
}

#[test]
fn turning_announcing_off_closes_every_socket_at_once() {
    let mut bench = Bench::started();
    bench.sent();
    assert_eq!(bench.open(), [ip(PC)]);
    bench.announcer.set_announcing(false);
    assert!(bench.open().is_empty());
    assert_eq!(bench.announcer.wait(bench.now), None, "the thread sleeps");
    bench.after(60_000);
    assert_eq!((bench.open(), bench.sent()), (Vec::new(), Vec::new()));
    // And on again, at once.
    bench.announcer.set_announcing(true);
    bench.step();
    assert_eq!(bench.open(), [ip(PC)]);
    assert_eq!(bench.sent().len(), 2);
}

#[test]
fn without_a_game_there_is_no_socket() {
    let mut bench = Bench::new(vec![adapter("eth0", PC)]);
    bench.announcer.set_announcing(true);
    bench.step();
    assert!(bench.announcer.announcing());
    assert_eq!((bench.open(), bench.sent()), (Vec::new(), Vec::new()));
    assert_eq!(bench.announcer.wait(bench.now), None);
    // A reading that was under way when announcing ended opens nothing.
    bench.announcer.set_game(Some(game()));
    let adapters = bench.net.adapters();
    bench.announcer.set_announcing(false);
    bench
        .announcer
        .set_adapters(bench.now, adapters, &bench.net);
    assert!(bench.open().is_empty());
}

#[test]
fn a_change_of_adapters_is_seen_within_ten_seconds() {
    let mut bench = Bench::new(vec![adapter("eth0", PC), adapter("wlan0", OTHER_PC)]);
    bench.start();
    assert_eq!(bench.net.wire().opened, 2);
    bench.net.wire().adapters = vec![adapter("eth0", PC), adapter("wlan0", "10.0.0.44")];
    bench.after(9999);
    assert_eq!(bench.open(), [ip(OTHER_PC), ip(PC)]);
    bench.after(1);
    assert_eq!(bench.open(), [ip("10.0.0.44"), ip(PC)]);
    assert_eq!(bench.net.wire().opened, 3, "eth0 keeps its socket");
    // Gone altogether, then back.
    bench.net.wire().adapters = Vec::new();
    bench.after(10_000);
    assert!(bench.open().is_empty());
    bench.net.wire().adapters = vec![adapter("eth0", PC)];
    bench.after(10_000);
    assert_eq!(bench.open(), [ip(PC)]);
    // A system that cannot list them leaves the sockets alone.
    bench
        .announcer
        .set_adapters(bench.now, Err("no".into()), &bench.net);
    assert_eq!(bench.open(), [ip(PC)]);
}

#[test]
fn a_failing_adapter_does_not_stop_the_others() {
    let mut bench = Bench::new(vec![adapter("eth0", PC), adapter("wlan0", OTHER_PC)]);
    bench.net.wire().unopenable.insert(ip(PC));
    bench.start();
    assert_eq!(bench.open(), [ip(OTHER_PC)]);
    assert_eq!(bench.sent().len(), 2);
    // It is tried again at the next reading.
    bench.net.wire().unopenable.clear();
    bench.after(10_000);
    assert_eq!(bench.open(), [ip(OTHER_PC), ip(PC)]);
    bench.sent();

    // One that sends nothing is closed, the adapters are read at the next wake and it gets a new
    // socket, while the other keeps announcing.
    bench.net.wire().unsendable = [Ipv4Addr::BROADCAST, ip("192.168.1.255")]
        .into_iter()
        .map(|to| (ip(PC), to))
        .collect();
    bench.after(2000);
    assert_eq!(bench.open(), [ip(OTHER_PC)]);
    assert_eq!(bench.sent().len(), 2);
    assert!(bench.announcer.wants_adapters(bench.now));
    bench.net.wire().unsendable.clear();
    bench.after(250);
    assert_eq!(bench.open(), [ip(OTHER_PC), ip(PC)]);
    bench.after(1750);
    assert_eq!(bench.sent().len(), 4);

    // With one destination left it keeps its socket, and the adapters are still read again.
    let opened = bench.net.wire().opened;
    bench
        .net
        .wire()
        .unsendable
        .insert((ip(PC), Ipv4Addr::BROADCAST));
    bench.after(2000);
    assert_eq!(bench.sent().len(), 3);
    assert!(bench.announcer.wants_adapters(bench.now));
    bench.after(250);
    assert_eq!(bench.net.wire().opened, opened);
}

#[test]
fn a_trouble_message_makes_a_row_with_its_code_and_age() {
    let mut bench = Bench::started();
    bench.hear(PHONE, "timeout");
    assert!(bench.after(250));
    assert_eq!(bench.rows(), [(PHONE.into(), "timeout", 0)]);
    assert!(!bench.after(4_999));
    assert_eq!(bench.rows(), [(PHONE.into(), "timeout", 4)]);
    // A later one replaces the code and starts the age again.
    bench.hear(PHONE, "refused");
    assert!(bench.after(1));
    assert_eq!(bench.rows(), [(PHONE.into(), "refused", 0)]);
}

#[test]
fn a_message_counts_only_with_our_id_and_port_from_the_adapters_subnet() {
    let mut bench = Bench::new(vec![adapter("eth0", PC), adapter("wlan0", OTHER_PC)]);
    bench.start();
    let other_id = "f123456789abcdef0123456789abcdef";
    bench
        .net
        .put(PC, PHONE, trouble(other_id, 13337, "timeout"));
    bench.net.put(PC, PHONE, trouble(ID, 13338, "timeout"));
    bench.net.put(PC, PHONE, trouble(ID, 13337, "other"));
    bench.net.put(PC, PHONE, "not JSON");
    bench.net.put(PC, PHONE, {
        let mut long = trouble(ID, 13337, "timeout").into_bytes();
        long.resize(2000, b' ');
        long
    });
    // Private, but not in the subnet of the adapter that heard it, even if it is the other's.
    bench.hear("192.168.2.9", "timeout");
    bench.hear("10.0.0.9", "timeout");
    bench.hear("fe80::1", "timeout");
    assert!(!bench.after(250));
    assert_eq!(bench.rows(), []);
    bench
        .net
        .put(OTHER_PC, "10.0.0.9", trouble(ID, 13337, "timeout"));
    assert!(bench.after(250));
    assert_eq!(bench.addresses(), ["10.0.0.9"]);

    // In the subnet, but not a private address.
    let mut public = adapter("eth1", "192.168.0.5");
    public.prefix = 1;
    let mut bench = Bench::new(vec![public]);
    bench.start();
    bench
        .net
        .put("192.168.0.5", "203.0.113.9", trouble(ID, 13337, "timeout"));
    assert!(!bench.after(250));
    assert_eq!(bench.rows(), []);
}

#[test]
fn a_source_counts_once_in_a_second() {
    let mut bench = Bench::started();
    bench.hear(PHONE, "timeout");
    bench.hear(PHONE, "refused");
    assert!(bench.after(250));
    assert_eq!(bench.rows(), [(PHONE.into(), "timeout", 0)]);
    bench.hear(PHONE, "refused");
    assert!(!bench.after(999));
    bench.hear(PHONE, "refused");
    assert!(bench.after(1));
    assert_eq!(bench.rows(), [(PHONE.into(), "refused", 0)]);
}

#[test]
fn a_flood_leaves_eight_rows_and_a_bounded_reading() {
    let mut bench = Bench::started();
    for round in 0..3 {
        for last in 10..=200 {
            bench.hear(&format!("192.168.1.{last}"), "timeout");
        }
        assert!(bench.after(1000), "{round}");
        let expected: Vec<String> = (10..18).map(|last| format!("192.168.1.{last}")).collect();
        assert_eq!(bench.addresses(), expected, "{round}");
        // What one reading leaves waits for the next.
        let left = bench.net.wire().waiting[&ip(PC)].len();
        assert_eq!(left, 191 - MAX_DATAGRAMS, "{round}");
        bench.net.wire().waiting.clear();
    }
}

#[test]
fn a_row_goes_after_two_minutes() {
    let mut bench = Bench::started();
    bench.hear(PHONE, "timeout");
    bench.after(0);
    bench.announcer.set_announcing(false);
    assert_eq!(bench.announcer.wait(bench.now), Some(KEPT));
    assert!(!bench.after(119_999));
    assert_eq!(bench.rows(), [(PHONE.into(), "timeout", 119)]);
    assert_eq!(
        bench.announcer.wait(bench.now),
        Some(Duration::from_millis(1))
    );
    assert!(bench.after(1));
    assert_eq!(bench.rows(), []);
    assert_eq!(bench.announcer.wait(bench.now), None);
}

#[test]
fn a_connection_removes_the_row_of_its_address_only() {
    let mut bench = Bench::started();
    bench.hear(PHONE, "timeout");
    bench.hear("192.168.1.10", "refused");
    bench.after(250);
    assert!(!bench.connected("192.168.1.11"));
    assert!(!bench.connected("::1"));
    assert!(bench.connected(PHONE));
    assert_eq!(bench.addresses(), ["192.168.1.10"]);
    // An IPv4 address mapped into IPv6 is the IPv4 one.
    assert!(bench.connected("::ffff:192.168.1.10"));
    assert_eq!(bench.rows(), []);
}

#[test]
fn a_source_that_got_in_is_ignored_for_ten_seconds() {
    let mut bench = Bench::started();
    bench.hear(PHONE, "timeout");
    assert!(bench.after(250));
    assert!(bench.connected(PHONE));
    // The client's later repeats, past the second that one source counts once in.
    for _ in 0..2 {
        bench.hear(PHONE, "timeout");
        assert!(!bench.after(1000));
        assert_eq!(bench.rows(), []);
    }
    // Another source is not held back.
    bench.hear("192.168.1.10", "refused");
    assert!(bench.after(0));
    bench.hear(PHONE, "refused");
    assert!(!bench.after(7999));
    assert_eq!(bench.addresses(), ["192.168.1.10"]);
    bench.hear(PHONE, "refused");
    assert!(bench.after(1));
    assert_eq!(bench.addresses(), ["192.168.1.10", PHONE]);

    // A later connection starts the time again, and one from a device without a row counts too.
    assert!(!bench.connected("192.168.1.20"));
    bench.after(9000);
    assert!(!bench.connected("::ffff:192.168.1.20"));
    bench.hear("192.168.1.20", "timeout");
    assert!(!bench.after(9999));
    bench.hear("192.168.1.20", "timeout");
    assert!(bench.after(1));
}
