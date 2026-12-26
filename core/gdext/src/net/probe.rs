//! Gathers the facts about one host. Every socket is non-blocking and one thread turns them
//! all, so that cancellation takes effect within one tick. Only the requested host is
//! contacted.
use super::{
    marks,
    verdict::{on_link, outside_every_subnet, Facts, Interface, Kind, Ping, Reply, Tcp},
};
use if_addrs::IfAddr;
use serde_json::Value;
use socket2::{Domain, Protocol, SockAddr, Socket, Type};
use std::{
    io,
    net::{Ipv4Addr, Ipv6Addr, SocketAddr, UdpSocket},
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::{Duration, Instant},
};

/// The discovery request of `docs/discovery.md`, byte for byte.
const DISCOVER: &[u8] = br#"{"t":"couchcoop-discover","v":1}"#;
const REPLY_TYPE: &str = "couchcoop-host";
pub(super) const DISCOVERY_PORTS: [u16; 4] = [13337, 13338, 13339, 13340];
const MAX_REPLY_BYTES: usize = 16 * 1024;
const MAX_REPLY_DEPTH: usize = 16;
const MAX_INTEGER_DIGITS: usize = 32;
const MAX_REPLIES: usize = 8;

/// `MSG_NOSIGNAL`. A send to a connection that has just been reset would otherwise raise
/// SIGPIPE, which ends an app that loads this library: Rust ignores the signal only in its own
/// executables.
const SEND_FLAGS: i32 = if cfg!(any(target_os = "linux", target_os = "android")) {
    0x4000
} else {
    0
};

const TICK: Duration = Duration::from_millis(5);
/// When the discovery request and the ping are sent. Either datagram can be lost.
const SENDS: [Duration; 3] = [
    Duration::ZERO,
    Duration::from_millis(400),
    Duration::from_millis(1000),
];
/// A failed connect waits this long for the host to answer another way.
const SETTLE: Duration = Duration::from_millis(1500);
/// A ping is only reported as unanswered after this long.
const PING_WAIT: Duration = Duration::from_millis(1000);

#[derive(Clone, Debug)]
pub(super) struct Request {
    pub host: Ipv4Addr,
    pub port: u16,
    pub timeout: Duration,
}

impl Request {
    /// `{"host": "<IPv4 literal>", "port": n, "timeoutMs": 4500}`. The caller resolves names.
    pub(super) fn parse(text: &str) -> Option<Self> {
        let value: Value = serde_json::from_str(text).ok()?;
        let literal = value.get("host")?.as_str()?;
        let host: Ipv4Addr = literal.parse().ok()?;
        if host.to_string() != literal
            || host.is_unspecified()
            || host.is_broadcast()
            || host.is_multicast()
        {
            return None;
        }
        let port = u16::try_from(value.get("port")?.as_u64()?)
            .ok()
            .filter(|p| *p != 0)?;
        let timeout = match value.get("timeoutMs") {
            None => 4500,
            Some(ms) => ms.as_u64().filter(|ms| (100..=30_000).contains(ms))?,
        };
        Some(Self {
            host,
            port,
            timeout: Duration::from_millis(timeout),
        })
    }
}

fn interfaces() -> Option<Vec<Interface>> {
    let mut list: Vec<Interface> = if_addrs::get_if_addrs()
        .ok()?
        .into_iter()
        .filter(|i| i.is_oper_up() && !i.is_loopback())
        .filter_map(|i| match i.addr {
            IfAddr::V4(v4) => Some(Interface {
                kind: Kind::of(&i.name),
                name: i.name,
                address: v4.ip,
                prefix: v4.prefixlen,
            }),
            IfAddr::V6(_) => None,
        })
        .collect();
    list.sort_by(|a, b| (&a.name, a.address).cmp(&(&b.name, b.address)));
    Some(list)
}

/// The address the chosen route would send from. Connecting a UDP socket sends nothing.
fn route_source(host: Ipv4Addr, port: u16) -> Option<Ipv4Addr> {
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    socket.connect((host, port)).ok()?;
    match socket.local_addr().ok()? {
        SocketAddr::V4(local) if !local.ip().is_unspecified() => Some(*local.ip()),
        _ => None,
    }
}

fn outcome(error: &io::Error) -> Tcp {
    use io::ErrorKind;
    match error.kind() {
        ErrorKind::ConnectionRefused => Tcp::Refused,
        ErrorKind::HostUnreachable => Tcp::Unreachable,
        ErrorKind::NetworkUnreachable | ErrorKind::NetworkDown => Tcp::NetUnreachable,
        ErrorKind::PermissionDenied => Tcp::Denied,
        ErrorKind::TimedOut => Tcp::Timeout,
        _ => Tcp::Error,
    }
}

/// A non-blocking connect reports that it has started with EINPROGRESS or WSAEWOULDBLOCK.
fn in_progress(error: &io::Error) -> bool {
    let code = if cfg!(any(target_os = "linux", target_os = "android")) {
        115
    } else if cfg!(windows) {
        10035
    } else {
        36
    };
    error.kind() == io::ErrorKind::WouldBlock || error.raw_os_error() == Some(code)
}

struct Connect {
    socket: Option<Socket>,
    result: Option<Tcp>,
}

impl Connect {
    fn start(address: SocketAddr) -> Self {
        let started = (|| {
            let socket = Socket::new(Domain::IPV4, Type::STREAM, Some(Protocol::TCP))?;
            socket.set_nonblocking(true)?;
            match socket.connect(&SockAddr::from(address)) {
                Ok(()) => Ok(socket),
                Err(error) if in_progress(&error) => Ok(socket),
                Err(error) => Err(error),
            }
        })();
        match started {
            Ok(socket) => Self {
                socket: Some(socket),
                result: None,
            },
            Err(error) => Self {
                socket: None,
                result: Some(outcome(&error)),
            },
        }
    }

    /// True on the tick that decides the result.
    ///
    /// Only a send that the socket takes shows that it is connected: Windows can name the peer
    /// of a socket that is still connecting. Sending no bytes puts nothing on the wire.
    fn poll(&mut self) -> bool {
        let Some(socket) = self.socket.as_ref() else {
            return false;
        };
        let result = match socket.take_error() {
            Ok(Some(error)) | Err(error) => outcome(&error),
            Ok(None) => match socket.send_with_flags(&[], SEND_FLAGS) {
                Ok(_) => Tcp::Ok,
                // Still connecting: Linux says it would block, Windows that it is not
                // connected. A failure that came in between is read on the next tick.
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::NotConnected
                    ) =>
                {
                    return false
                }
                Err(error) => outcome(&error),
            },
        };
        self.result = Some(result);
        self.socket = None;
        true
    }
}

fn discovery_socket() -> Option<UdpSocket> {
    let socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0)).ok()?;
    socket.set_nonblocking(true).ok()?;
    Some(socket)
}

/// An ICMP datagram socket, which Android lets any app open. Desktop Linux may refuse it
/// (`ping_group_range`), and Windows has none: the ping is then not measured.
fn ping_socket() -> Option<UdpSocket> {
    if cfg!(windows) {
        return None;
    }
    let socket = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::ICMPV4)).ok()?;
    socket.set_nonblocking(true).ok()?;
    Some(socket.into())
}

fn echo_request(sequence: u16) -> [u8; 16] {
    let mut packet = [0u8; 16];
    packet[0] = 8;
    packet[6..8].copy_from_slice(&sequence.to_be_bytes());
    let mut sum: u32 = packet
        .chunks_exact(2)
        .map(|pair| u32::from(u16::from_be_bytes([pair[0], pair[1]])))
        .sum();
    while sum > 0xffff {
        sum = (sum & 0xffff) + (sum >> 16);
    }
    packet[2..4].copy_from_slice(&(!(sum as u16)).to_be_bytes());
    packet
}

fn is_echo_reply(bytes: &[u8]) -> bool {
    // Some systems deliver the IP header in front of the message.
    let message = match bytes.first() {
        Some(first) if first >> 4 == 4 => bytes.get(usize::from(first & 15) * 4..),
        _ => Some(bytes),
    };
    message.is_some_and(|m| m.len() >= 8 && m[0] == 0 && m[1] == 0)
}

/// The limits of `docs/discovery.md` on nesting, integer length and the NUL escape. They are
/// checked on the bytes as they came: parsing makes a long integer a float and keeps only the
/// last of two equal keys. The grammar is the parser's to check.
fn within_limits(bytes: &[u8]) -> bool {
    let (mut depth, mut at) = (0usize, 0);
    while at < bytes.len() {
        match bytes[at] {
            b'"' => {
                at += 1;
                while at < bytes.len() && bytes[at] != b'"' {
                    if bytes[at] == b'\\' {
                        if bytes[at..].starts_with(br"\u0000") {
                            return false;
                        }
                        at += 1;
                    }
                    at += 1;
                }
            }
            b'[' | b'{' => {
                depth += 1;
                if depth > MAX_REPLY_DEPTH {
                    return false;
                }
            }
            b']' | b'}' => depth = depth.saturating_sub(1),
            b'-' | b'0'..=b'9' => {
                let number = bytes[at..]
                    .iter()
                    .take_while(|b| matches!(b, b'0'..=b'9' | b'-' | b'+' | b'.' | b'e' | b'E'));
                let (mut length, mut digits, mut integer) = (0, 0, true);
                for byte in number {
                    length += 1;
                    digits += usize::from(byte.is_ascii_digit());
                    integer &= !matches!(byte, b'.' | b'e' | b'E');
                }
                if integer && digits > MAX_INTEGER_DIGITS {
                    return false;
                }
                at += length - 1;
            }
            _ => {}
        }
        at += 1;
    }
    true
}

fn advertised_host(host: &str) -> bool {
    if host.is_empty() || host.chars().count() > 253 {
        return false;
    }
    if host.contains(':') {
        let bare = host
            .strip_prefix('[')
            .and_then(|h| h.strip_suffix(']'))
            .unwrap_or(host);
        return bare.parse::<Ipv6Addr>().is_ok();
    }
    host.chars().all(|c| {
        !is_enclosed_letter(c)
            && (c.is_alphanumeric() || is_mark(c) || matches!(c, '.' | '_' | '-'))
    })
}

/// Circled and squared letters are symbols (category So), which `docs/discovery.md` does not
/// allow, but `char::is_alphanumeric` counts them as alphabetic.
fn is_enclosed_letter(c: char) -> bool {
    matches!(
        c,
        '\u{24b6}'..='\u{24e9}'
            | '\u{1f130}'..='\u{1f149}'
            | '\u{1f150}'..='\u{1f169}'
            | '\u{1f170}'..='\u{1f189}'
    )
}

fn is_mark(c: char) -> bool {
    let after = marks::RANGES.partition_point(|&(first, _)| first <= c);
    after > 0 && c <= marks::RANGES[after - 1].1
}

/// Validates a discovery reply as `docs/discovery.md` requires.
pub(super) fn parse_reply(bytes: &[u8]) -> Option<Reply> {
    if bytes.len() > MAX_REPLY_BYTES || !within_limits(bytes) {
        return None;
    }
    let value: Value = serde_json::from_slice(bytes).ok()?;
    let fields = value.as_object()?;
    if fields.get("t")?.as_str()? != REPLY_TYPE || fields.get("v")?.as_u64()? != 1 {
        return None;
    }
    let advisory = |key: &str| match fields.get(key)? {
        Value::Null => Some(None),
        Value::String(text) if text.chars().count() <= 512 => Some(Some(text.clone())),
        _ => None,
    };
    let host = fields.get("host")?.as_str()?;
    let port = u16::try_from(fields.get("port")?.as_u64()?).ok()?;
    if port == 0 || !advertised_host(host) {
        return None;
    }
    Some(Reply {
        host: host.to_owned(),
        port,
        name: advisory("name")?,
        url: advisory("url")?,
    })
}

/// Whether the run has learnt what it can. `remote` is a host outside every subnet of this
/// device: when it has answered nothing at all, waiting out its connect adds nothing.
fn finished(
    connect: Option<Tcp>,
    other_port: bool,
    heard: bool,
    remote: bool,
    elapsed: Duration,
) -> bool {
    match connect {
        Some(Tcp::Ok | Tcp::Denied) => true,
        Some(_) => other_port || elapsed >= SETTLE,
        None => remote && !heard && elapsed >= SETTLE,
    }
}

fn elapsed_ms(since: Instant) -> u64 {
    u64::try_from(since.elapsed().as_millis()).unwrap_or(u64::MAX)
}

/// Runs the probes until the facts are settled or the timeout passes. `None` when cancelled.
pub(super) fn gather(
    request: &Request,
    discovery_ports: &[u16],
    cancelled: &AtomicBool,
) -> Option<Facts> {
    // A run can be cancelled before its thread is scheduled: the host is then not contacted.
    if cancelled.load(Ordering::Acquire) {
        return None;
    }
    let started = Instant::now();
    let host = request.host;
    let mut connect = Connect::start((host, request.port).into());
    let discovery = discovery_socket();
    let ping = ping_socket();
    let interfaces = interfaces();
    let source = route_source(host, request.port);
    let remote = outside_every_subnet(host, interfaces.as_deref());
    let mut tcp_ms = 0;
    let mut replies: Vec<Reply> = Vec::new();
    let mut sends = 0;
    let mut ping_sent: Option<Instant> = None;
    let mut ping_ms = None;
    let mut buffer = vec![0u8; MAX_REPLY_BYTES + 1];
    loop {
        if cancelled.load(Ordering::Acquire) {
            return None;
        }
        if SENDS.get(sends).is_some_and(|at| started.elapsed() >= *at) {
            sends += 1;
            if let Some(socket) = &discovery {
                for port in discovery_ports {
                    // A failed send is the same as no answer; TCP names the cause.
                    let _ = socket.send_to(DISCOVER, (host, *port));
                }
            }
            if let Some(socket) = &ping {
                if socket
                    .send_to(&echo_request(sends as u16), (host, 0))
                    .is_ok()
                {
                    ping_sent.get_or_insert_with(Instant::now);
                }
            }
        }
        // Bounded reads: a peer must not be able to keep this thread from the deadline.
        // Errors are skipped; Windows reports a closed UDP port as one.
        if let Some(socket) = &discovery {
            for _ in 0..16 {
                match socket.recv_from(&mut buffer) {
                    Ok((size, from)) if from.ip() == host => {
                        if let Some(reply) = parse_reply(&buffer[..size]) {
                            if replies.len() < MAX_REPLIES && !replies.contains(&reply) {
                                replies.push(reply);
                            }
                        }
                    }
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                    _ => {}
                }
            }
        }
        if let (Some(socket), Some(sent), None) = (&ping, ping_sent, ping_ms) {
            for _ in 0..16 {
                match socket.recv_from(&mut buffer) {
                    Ok((size, from)) if from.ip() == host && is_echo_reply(&buffer[..size]) => {
                        ping_ms = Some(elapsed_ms(sent));
                        break;
                    }
                    Err(error) if error.kind() == io::ErrorKind::WouldBlock => break,
                    _ => {}
                }
            }
        }
        if connect.poll() {
            tcp_ms = elapsed_ms(started);
        }
        let done = finished(
            connect.result,
            replies.iter().any(|r| r.port != request.port),
            !replies.is_empty() || ping_ms.is_some(),
            remote,
            started.elapsed(),
        );
        if done || started.elapsed() >= request.timeout {
            break;
        }
        thread::sleep(TICK);
    }
    if connect.result.is_none() {
        tcp_ms = elapsed_ms(started);
    }
    let ping = match (ping_ms, ping_sent) {
        (Some(_), _) => Ping::Answer,
        (None, Some(sent)) if sent.elapsed() >= PING_WAIT => Ping::NoAnswer,
        _ => Ping::NotMeasured,
    };
    replies.sort_by_key(|r| r.port);
    Some(Facts {
        host,
        port: request.port,
        on_link: on_link(host, interfaces.as_deref(), source),
        interfaces,
        source,
        tcp: connect.result.unwrap_or(Tcp::Timeout),
        tcp_ms,
        discovery: replies,
        ping,
        ping_ms,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests() {
        let parse = |host: &str, port: &str| {
            Request::parse(&format!(r#"{{"host":"{host}","port":{port}}}"#))
        };
        let good = parse("192.168.1.5", "13337").unwrap();
        assert_eq!(good.timeout, Duration::from_millis(4500));
        for host in [
            "example.local",
            "192.168.001.5",
            "192.168.1",
            " 10.0.0.1",
            "::1",
            "0.0.0.0",
            "255.255.255.255",
            "224.0.0.1",
        ] {
            assert!(parse(host, "1").is_none(), "{host}");
        }
        for port in ["0", "65536", "-1", "1.0", "\"80\""] {
            assert!(parse("10.0.0.1", port).is_none(), "{port}");
        }
        assert!(Request::parse(r#"{"host":"10.0.0.1","port":1,"timeoutMs":60000}"#).is_none());
        assert!(Request::parse("{").is_none());
    }

    #[test]
    fn replies() {
        let good = r#"{"t":"couchcoop-host","v":1,"host":"192.168.1.5","port":13338,"url":null,"name":"Den"}"#;
        assert_eq!(parse_reply(good.as_bytes()).unwrap().port, 13338);
        let extra = |x: &str| good.replace("null", &format!("null,\"x\":{x}"));
        // Arrays inside the reply's own object, which is one level.
        let nested = |arrays: usize| format!("{}{}", "[".repeat(arrays), "]".repeat(arrays));
        let digits = |n: usize| "7".repeat(n);
        for bad in [
            good.replace("couchcoop-host", "other"),
            good.replace(r#""v":1"#, r#""v":1.0"#),
            good.replace("13338", "0"),
            good.replace("13338", "\"13338\""),
            good.replace("192.168.1.5", ""),
            good.replace("192.168.1.5", "a/b"),
            good.replace("192.168.1.5", "a b"),
            good.replace("192.168.1.5", "a\u{20ac}.local"),
            good.replace("192.168.1.5", "\u{24b6}.local"),
            good.replace("192.168.1.5", "\u{1f130}.local"),
            good.replace(r#","url":null"#, ""),
            good.replace("Den", "D\\u0000n"),
            good.replace("Den", "D\\\\\\u0000n"),
            good.replace("Den", &"n".repeat(513)),
            extra(&nested(16)),
            extra(&format!("{},\"x\":1", nested(16))),
            extra(&digits(33)),
            extra(&format!("[-{}]", digits(33))),
            extra(&format!("{},\"x\":1", digits(33))),
            extra(r#""a\u0000","x":1"#),
            format!("{good}{}", " ".repeat(MAX_REPLY_BYTES)),
        ] {
            assert!(parse_reply(bad.as_bytes()).is_none(), "{bad:.160}");
        }
        for fine in [
            extra(&nested(15)),
            extra(&digits(32)),
            extra(&format!("-{}", digits(32))),
            extra(&format!("{}.5", digits(33))),
            extra(&format!("{}e1", digits(33))),
            extra(&format!("\"{}\"", digits(33))),
            extra(&format!("\"\\\"{}\"", "[".repeat(20))),
            extra("[true,false,null]"),
            good.replace("Den", r"D\\u0000n"),
        ] {
            assert!(parse_reply(fine.as_bytes()).is_some(), "{fine:.160}");
        }
        for host in [
            "caf\u{e9}.local",
            "cafe\u{301}.local",
            "\u{939}\u{93f}\u{928}\u{94d}\u{926}\u{940}.local",
        ] {
            let reply = parse_reply(good.replace("192.168.1.5", host).as_bytes());
            assert_eq!(reply.map(|r| r.host).as_deref(), Some(host));
        }
    }

    #[test]
    fn mark_ranges() {
        assert!(marks::RANGES.windows(2).all(|w| w[0].1 < w[1].0));
        for mark in ['\u{300}', '\u{36f}', '\u{94d}', '\u{20dd}', '\u{e0100}'] {
            assert!(is_mark(mark), "{mark:?}");
        }
        for other in ['a', '\u{2ff}', '\u{370}', '\u{20ac}', '\u{10ffff}', '\0'] {
            assert!(!is_mark(other), "{other:?}");
        }
    }

    #[test]
    fn a_cancelled_run_contacts_nothing() {
        let listener = std::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        listener.set_nonblocking(true).unwrap();
        let request = Request {
            host: Ipv4Addr::LOCALHOST,
            port: listener.local_addr().unwrap().port(),
            timeout: Duration::from_millis(4500),
        };
        assert!(gather(&request, &[], &AtomicBool::new(true)).is_none());
        let waiting = listener.accept().map_err(|e| e.kind());
        assert!(
            matches!(waiting, Err(io::ErrorKind::WouldBlock)),
            "{waiting:?}"
        );
    }

    // A listener with a full queue drops the next request, so that connect stays unanswered.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_connecting_socket_is_not_decided() {
        let listener = Socket::new(Domain::IPV4, Type::STREAM, Some(Protocol::TCP)).unwrap();
        listener
            .bind(&SockAddr::from(SocketAddr::from((Ipv4Addr::LOCALHOST, 0))))
            .unwrap();
        listener.listen(0).unwrap();
        let address = listener.local_addr().unwrap().as_socket().unwrap();
        let _queued = std::net::TcpStream::connect(address).unwrap();
        let mut connect = Connect::start(address);
        for _ in 0..20 {
            assert!(!connect.poll(), "{:?}", connect.result);
            thread::sleep(TICK);
        }
    }

    #[test]
    fn a_silent_remote_host_ends_the_run_early() {
        let at = |connect, heard, remote, ms| {
            finished(connect, false, heard, remote, Duration::from_millis(ms))
        };
        assert!(!at(None, false, true, 1499));
        assert!(at(None, false, true, 1500));
        // A neighbour's silence is read from how long it lasts, and a host that was heard may
        // still accept the connection.
        assert!(!at(None, false, false, 4000));
        assert!(!at(None, true, true, 4000));
    }

    #[test]
    fn echo_packets() {
        let packet = echo_request(1);
        let sum: u32 = packet
            .chunks_exact(2)
            .map(|p| u32::from(u16::from_be_bytes([p[0], p[1]])))
            .sum();
        assert_eq!((sum & 0xffff) + (sum >> 16), 0xffff);
        assert!(is_echo_reply(&[0; 8]));
        assert!(!is_echo_reply(&packet));
        let mut with_header = vec![0x45; 1];
        with_header.resize(28, 0);
        assert!(is_echo_reply(&with_header));
    }
}
