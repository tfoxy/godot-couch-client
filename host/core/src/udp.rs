//! The real network of [`crate::announce::Net`].

use std::io;
use std::net::{IpAddr, Ipv4Addr, SocketAddrV4, UdpSocket};

use crate::address::Adapter;
use crate::announce::{Link, Net};
use crate::os;

pub(crate) struct System;

impl Net for System {
    fn adapters(&self) -> Result<Vec<Adapter>, String> {
        os::adapters()
    }

    fn open(&self, address: Ipv4Addr) -> io::Result<Box<dyn Link>> {
        // Port 0: the system picks a free one.
        Ok(Box::new(bind(SocketAddrV4::new(address, 0))?))
    }
}

fn bind(address: SocketAddrV4) -> io::Result<Udp> {
    let socket = UdpSocket::bind(address)?;
    socket.set_broadcast(true)?;
    socket.set_nonblocking(true)?;
    Ok(Udp(socket))
}

struct Udp(UdpSocket);

impl Link for Udp {
    fn send(&mut self, datagram: &[u8], to: SocketAddrV4) -> io::Result<()> {
        self.0.send_to(datagram, to).map(drop)
    }

    fn receive(&mut self, buffer: &mut [u8]) -> Option<io::Result<(usize, IpAddr)>> {
        match self.0.recv_from(buffer) {
            Ok((length, source)) => Some(Ok((length, source.ip()))),
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => None,
            Err(error) => Some(Err(error)),
        }
    }
}

#[cfg(test)]
mod tests {
    use std::thread;
    use std::time::{Duration, Instant};

    use super::*;
    use crate::announce::PORT;

    /// The announcing socket needs no particular port: with [`PORT`] held by another socket on
    /// this PC, it opens, what it sends leaves, and an answer to its source port arrives. Over the
    /// loopback, so that nothing reaches a network.
    #[test]
    fn a_held_announcement_port_does_not_stop_announcing() {
        // An address of this run's own, so that runs side by side do not meet. Only Linux has all
        // of 127/8 without being told.
        let [high, low] = (std::process::id() as u16).to_be_bytes();
        let host = if cfg!(target_os = "linux") {
            Ipv4Addr::new(127, 77, high, low)
        } else {
            Ipv4Addr::LOCALHOST
        };
        // The other socket is the client that answers. A program that holds the port on every
        // address holds it here too; the client then listens on any other port.
        let (held, client) = match UdpSocket::bind((host, PORT)) {
            Ok(client) => (true, client),
            Err(error) => {
                assert_eq!(error.kind(), io::ErrorKind::AddrInUse);
                (false, UdpSocket::bind((host, 0)).unwrap())
            }
        };
        client
            .set_read_timeout(Some(Duration::from_secs(10)))
            .unwrap();
        let mut link = System.open(host).unwrap();
        let std::net::SocketAddr::V4(client_at) = client.local_addr().unwrap() else {
            panic!("not an IPv4 socket");
        };
        assert!(!held || client_at.port() == PORT);
        link.send(b"announcement", client_at).unwrap();
        let mut buffer = [0; 64];
        let (length, from) = client.recv_from(&mut buffer).unwrap();
        assert_eq!(&buffer[..length], b"announcement");
        assert_ne!(from.port(), PORT);
        client.send_to(b"trouble", from).unwrap();
        let (length, source) = next(&mut *link, &mut buffer);
        assert_eq!(&buffer[..length], b"trouble");
        assert_eq!(source, IpAddr::V4(host));
    }

    /// What arrives next at `link`.
    fn next(link: &mut dyn Link, buffer: &mut [u8]) -> (usize, IpAddr) {
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            if let Some(received) = link.receive(buffer) {
                return received.unwrap();
            }
            assert!(Instant::now() < deadline, "nothing on the loopback");
            thread::sleep(Duration::from_millis(1));
        }
    }

    /// Over the loopback, so that nothing reaches a network.
    #[test]
    fn a_bound_socket_sends_and_receives_without_blocking_and_closes() {
        let any = SocketAddrV4::new(Ipv4Addr::LOCALHOST, 0);
        let client = UdpSocket::bind(any).unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(10)))
            .unwrap();
        let std::net::SocketAddr::V4(client_at) = client.local_addr().unwrap() else {
            panic!("not an IPv4 socket");
        };
        let mut link = bind(any).unwrap();
        let mut buffer = [0; 64];
        assert!(link.receive(&mut buffer).is_none(), "nothing has been sent");

        link.send(b"announcement", client_at).unwrap();
        let (length, host) = client.recv_from(&mut buffer).unwrap();
        assert_eq!(&buffer[..length], b"announcement");
        client.send_to(b"trouble", host).unwrap();
        let (length, source) = next(&mut link, &mut buffer);
        assert_eq!(&buffer[..length], b"trouble");
        assert_eq!(source, IpAddr::V4(Ipv4Addr::LOCALHOST));

        drop(link);
        // The port is free again only when the socket is closed.
        UdpSocket::bind(host).unwrap();
    }
}
