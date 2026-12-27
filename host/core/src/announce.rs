//! Announcing the game on each LAN, and keeping who could not get in.
//!
//! The [`Announcer`] holds the sockets and the rows of trouble. It takes the time as a value and
//! reaches the network through [`Net`], so that its rules can be checked with a clock and sockets
//! that no test machine has. The host's thread calls it; so do the requests, under the same lock.

use std::io;
use std::net::{IpAddr, Ipv4Addr, SocketAddrV4};
use std::time::{Duration, Instant};

use crate::address::{self, Adapter};
use crate::codec::{self, Trouble};

/// Announcements go to this UDP port. They leave from a port the system picks, so that another
/// program on this PC may hold this one.
pub(crate) const PORT: u16 = 13336;
const SEND_EVERY: Duration = Duration::from_secs(2);
const READ_EVERY: Duration = Duration::from_secs(10);
/// How often the sockets are read while announcing.
const TICK: Duration = Duration::from_millis(250);
/// A row goes this long after its last message.
const KEPT: Duration = Duration::from_secs(120);
/// One source counts at most once in this time.
const PER_SOURCE: Duration = Duration::from_secs(1);
/// A source that got in counts again only after this long, so that a late repeat of what it sent
/// before does not bring its row back.
const GOT_IN: Duration = Duration::from_secs(10);
const MAX_ROWS: usize = 8;
/// The most datagrams one socket is read for at a time, so that a flood cannot keep the lock.
const MAX_DATAGRAMS: usize = 64;

/// The network, as the announcer uses it.
pub(crate) trait Net: Send + Sync {
    /// The adapters of this PC.
    fn adapters(&self) -> Result<Vec<Adapter>, String>;
    /// A socket bound to `address`, on a port the system picks, that may broadcast and never
    /// blocks.
    fn open(&self, address: Ipv4Addr) -> io::Result<Box<dyn Link>>;
}

/// One bound socket.
pub(crate) trait Link: Send {
    fn send(&mut self, datagram: &[u8], to: SocketAddrV4) -> io::Result<()>;
    /// The next datagram, with its length and source. `None` when none is waiting; an error loses
    /// at most the datagram it is about.
    fn receive(&mut self, buffer: &mut [u8]) -> Option<io::Result<(usize, IpAddr)>>;
}

/// What an announcement says, and what a trouble message must name.
#[derive(Debug, PartialEq)]
pub(crate) struct Game {
    pub id: String,
    pub port: u16,
    pub name: String,
}

/// The socket of one adapter.
struct End {
    adapter: String,
    address: Ipv4Addr,
    prefix: u8,
    link: Box<dyn Link>,
}

/// A device that said its connection failed.
struct Row {
    address: Ipv4Addr,
    code: &'static str,
    at: Instant,
}

impl Row {
    fn kept(&self, now: Instant) -> bool {
        now.saturating_duration_since(self.at) < KEPT
    }
}

#[derive(Default)]
pub(crate) struct Announcer {
    on: bool,
    game: Option<Game>,
    ends: Vec<End>,
    /// When the adapters are read next, and `None` for at once.
    read_at: Option<Instant>,
    /// When the next announcement goes, and `None` for at once.
    send_at: Option<Instant>,
    /// In the order of their first message.
    rows: Vec<Row>,
    /// The sources counted within [`PER_SOURCE`], which outlive their rows.
    counted: Vec<(Ipv4Addr, Instant)>,
    /// The private addresses that connected within [`GOT_IN`].
    got_in: Vec<(Ipv4Addr, Instant)>,
}

fn due(at: Option<Instant>, now: Instant) -> bool {
    at.is_none_or(|at| now >= at)
}

/// The mask of a subnet with `prefix` leading bits, for 1 to 32.
fn mask(prefix: u8) -> u32 {
    u32::MAX << (32 - u32::from(prefix))
}

impl Announcer {
    pub(crate) const fn new() -> Self {
        Self {
            on: false,
            game: None,
            ends: Vec::new(),
            read_at: None,
            send_at: None,
            rows: Vec::new(),
            counted: Vec::new(),
            got_in: Vec::new(),
        }
    }

    pub(crate) fn announcing(&self) -> bool {
        self.on
    }

    /// Turning it off closes every socket before this returns. The rows stay.
    pub(crate) fn set_announcing(&mut self, on: bool) {
        self.on = on;
        if !on {
            self.close();
        }
    }

    /// Without a game there is nothing to say and no socket.
    pub(crate) fn set_game(&mut self, game: Option<Game>) {
        if game.is_none() {
            self.close();
        }
        self.game = game;
    }

    fn close(&mut self) {
        self.ends.clear();
        self.read_at = None;
        self.send_at = None;
    }

    fn active(&self) -> bool {
        self.on && self.game.is_some()
    }

    /// Whether [`Self::set_adapters`] is due.
    pub(crate) fn wants_adapters(&self, now: Instant) -> bool {
        self.active() && due(self.read_at, now)
    }

    /// Keeps the sockets of adapters that are as they were, closes the rest and opens the new
    /// ones. An adapter whose socket cannot be opened is tried again at the next reading. When the
    /// adapters cannot be listed, the sockets stay.
    pub(crate) fn set_adapters(
        &mut self,
        now: Instant,
        adapters: Result<Vec<Adapter>, String>,
        net: &dyn Net,
    ) {
        // Announcing can have ended while the adapters were being read.
        if !self.active() {
            return;
        }
        self.read_at = Some(now + READ_EVERY);
        let Ok(adapters) = adapters else {
            return;
        };
        let lans = address::lans(&adapters);
        self.ends.retain(|end| {
            lans.iter().any(|lan| {
                lan.adapter == end.adapter && lan.address == end.address && lan.prefix == end.prefix
            })
        });
        for lan in lans {
            if self.ends.iter().any(|end| end.adapter == lan.adapter) {
                continue;
            }
            if let Ok(link) = net.open(lan.address) {
                self.ends.push(End {
                    adapter: lan.adapter,
                    address: lan.address,
                    prefix: lan.prefix,
                    link,
                });
            }
        }
    }

    /// Drops the old rows. `true` when one went.
    pub(crate) fn expire(&mut self, now: Instant) -> bool {
        let before = self.rows.len();
        self.rows.retain(|row| row.kept(now));
        self.rows.len() != before
    }

    /// How long until the next row is old, or `None` without one.
    pub(crate) fn expires_in(&self, now: Instant) -> Option<Duration> {
        self.rows
            .iter()
            .map(|row| (row.at + KEPT).saturating_duration_since(now))
            .min()
    }

    /// Drops the old rows, reads what the sockets hold and announces when it is time. `true` when
    /// the rows changed.
    pub(crate) fn tick(&mut self, now: Instant) -> bool {
        let mut changed = self.expire(now);
        changed |= self.receive(now);
        if self.active() && due(self.send_at, now) {
            self.send(now);
        }
        changed
    }

    fn receive(&mut self, now: Instant) -> bool {
        let Some(game) = &self.game else {
            return false;
        };
        // One byte more than a trouble message may have, and room to tell the two apart.
        let mut buffer = [0; 1024];
        let mut heard = Vec::new();
        for end in &mut self.ends {
            for _ in 0..MAX_DATAGRAMS {
                let Some(datagram) = end.link.receive(&mut buffer) else {
                    break;
                };
                let Ok((length, IpAddr::V4(source))) = datagram else {
                    continue;
                };
                let Some(Trouble { id, port, code }) = codec::trouble(&buffer[..length]) else {
                    continue;
                };
                let near = source.is_private()
                    && u32::from(source) & mask(end.prefix)
                        == u32::from(end.address) & mask(end.prefix);
                if id == game.id && port == game.port && near {
                    heard.push((source, code));
                }
            }
        }
        let mut changed = false;
        for (source, code) in heard {
            changed |= self.count(now, source, code);
        }
        changed
    }

    /// One trouble message that passed every rule about its content and source.
    fn count(&mut self, now: Instant, source: Ipv4Addr, code: &'static str) -> bool {
        self.counted
            .retain(|&(_, at)| now.saturating_duration_since(at) < PER_SOURCE);
        self.got_in
            .retain(|&(_, at)| now.saturating_duration_since(at) < GOT_IN);
        let mut ignored = self.counted.iter().chain(&self.got_in);
        if ignored.any(|&(other, _)| other == source) {
            return false;
        }
        let row = Row {
            address: source,
            code,
            at: now,
        };
        match self.rows.iter().position(|row| row.address == source) {
            Some(known) => self.rows[known] = row,
            None if self.rows.len() < MAX_ROWS => self.rows.push(row),
            None => return false,
        }
        self.counted.push((source, now));
        true
    }

    fn send(&mut self, now: Instant) {
        let Some(game) = &self.game else {
            return;
        };
        self.send_at = Some(now + SEND_EVERY);
        let mut failed = false;
        self.ends.retain_mut(|end| {
            // A client counts an announcement only when `host` is the address it came from.
            let host = end.address.to_string();
            let Some(text) = codec::announcement(&game.id, &host, game.port, &game.name) else {
                return true;
            };
            let directed = Ipv4Addr::from(u32::from(end.address) | !mask(end.prefix));
            let mut sent = false;
            for target in [Ipv4Addr::BROADCAST, directed] {
                match end
                    .link
                    .send(text.as_bytes(), SocketAddrV4::new(target, PORT))
                {
                    Ok(()) => sent = true,
                    Err(_) => failed = true,
                }
            }
            // A socket that sends nothing is closed, and the reading below opens another.
            sent
        });
        if failed {
            self.read_at = None;
        }
    }

    /// A device at `address` got in: its row goes, and it gets no new one for [`GOT_IN`]. `true`
    /// when it had a row.
    pub(crate) fn connected(&mut self, now: Instant, address: IpAddr) -> bool {
        // Only a private IPv4 address can have a row.
        let IpAddr::V4(address) = address.to_canonical() else {
            return false;
        };
        if !address.is_private() {
            return false;
        }
        self.got_in
            .retain(|&(other, at)| other != address && now.saturating_duration_since(at) < GOT_IN);
        self.got_in.push((address, now));
        let before = self.rows.len();
        self.rows.retain(|row| row.address != address);
        self.rows.len() != before
    }

    /// The rows as (address, code, whole seconds since the last message).
    pub(crate) fn rows(&self, now: Instant) -> Vec<(Ipv4Addr, &'static str, u64)> {
        self.rows
            .iter()
            .filter(|row| row.kept(now))
            .map(|row| {
                let age = now.saturating_duration_since(row.at).as_secs();
                (row.address, row.code, age)
            })
            .collect()
    }

    /// How long the thread may sleep before the next [`Self::tick`], or `None` until it is woken.
    pub(crate) fn wait(&self, now: Instant) -> Option<Duration> {
        if self.active() {
            return Some(TICK);
        }
        self.expires_in(now)
    }
}

#[cfg(test)]
pub(crate) mod fake;
#[cfg(test)]
mod tests;
