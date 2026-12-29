//! A network of the tests: adapters they name, and sockets that record what is sent and hand out
//! what a test puts in.

use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::io;
use std::net::{IpAddr, Ipv4Addr, SocketAddrV4};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use super::{Announcer, Link, Net};
use crate::address::{Adapter, Virtual};

#[derive(Default)]
pub(crate) struct Wire {
    pub adapters: Vec<Adapter>,
    /// How often a socket was opened.
    pub opened: usize,
    /// The addresses of the sockets that are open.
    pub open: Vec<Ipv4Addr>,
    /// Addresses that refuse a socket.
    pub unopenable: BTreeSet<Ipv4Addr>,
    /// Sends that fail, as (from, to).
    pub unsendable: BTreeSet<(Ipv4Addr, Ipv4Addr)>,
    /// What was sent, as (from, to, datagram).
    pub sent: Vec<(Ipv4Addr, SocketAddrV4, String)>,
    /// What waits at each address, with its source.
    pub waiting: BTreeMap<Ipv4Addr, VecDeque<(IpAddr, Vec<u8>)>>,
}

#[derive(Clone, Default)]
pub(crate) struct FakeNet(Arc<Mutex<Wire>>);

impl FakeNet {
    pub(crate) fn wire(&self) -> MutexGuard<'_, Wire> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(crate) fn put(&self, at: &str, source: &str, datagram: impl Into<Vec<u8>>) {
        self.wire()
            .waiting
            .entry(at.parse().unwrap())
            .or_default()
            .push_back((source.parse().unwrap(), datagram.into()));
    }
}

/// A wired adapter with a /24.
pub(crate) fn adapter(name: &str, address: &str) -> Adapter {
    Adapter {
        name: name.into(),
        kind: "Ethernet".into(),
        up: true,
        loopback: false,
        address: address.parse().unwrap(),
        origin: "Dhcp".into(),
        gateway: true,
        virtual_: Virtual::No,
        prefix: 24,
        index: None,
    }
}

impl Net for FakeNet {
    fn adapters(&self) -> Result<Vec<Adapter>, String> {
        Ok(self.wire().adapters.clone())
    }

    fn open(&self, address: Ipv4Addr) -> io::Result<Box<dyn Link>> {
        let mut wire = self.wire();
        if wire.unopenable.contains(&address) {
            return Err(io::ErrorKind::AddrInUse.into());
        }
        assert!(
            !wire.open.contains(&address),
            "two sockets at {address}: one adapter has one"
        );
        wire.opened += 1;
        wire.open.push(address);
        Ok(Box::new(FakeLink(self.clone(), address)))
    }
}

struct FakeLink(FakeNet, Ipv4Addr);

impl Link for FakeLink {
    fn send(&mut self, datagram: &[u8], to: SocketAddrV4) -> io::Result<()> {
        let mut wire = self.0.wire();
        if wire.unsendable.contains(&(self.1, *to.ip())) {
            return Err(io::ErrorKind::NetworkUnreachable.into());
        }
        let text = String::from_utf8(datagram.to_vec()).unwrap();
        wire.sent.push((self.1, to, text));
        Ok(())
    }

    fn receive(&mut self, buffer: &mut [u8]) -> Option<io::Result<(usize, IpAddr)>> {
        let (source, datagram) = self.0.wire().waiting.get_mut(&self.1)?.pop_front()?;
        let length = datagram.len().min(buffer.len());
        buffer[..length].copy_from_slice(&datagram[..length]);
        Some(Ok((length, source)))
    }
}

impl Drop for FakeLink {
    fn drop(&mut self) {
        let mut wire = self.0.wire();
        let at = wire.open.iter().position(|&open| open == self.1);
        wire.open.remove(at.expect("an open socket"));
    }
}

/// What a test does to the rows, which take minutes to age.
impl Announcer {
    /// A trouble message from `source` that passed every rule.
    pub(crate) fn hear(&mut self, source: &str) {
        assert!(self.count(Instant::now(), source.parse().unwrap(), "timeout"));
    }

    /// Lets `by` pass for every row.
    pub(crate) fn age(&mut self, by: Duration) {
        for row in &mut self.rows {
            row.at -= by;
        }
    }
}
