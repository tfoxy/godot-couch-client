//! Validate the canonical game origin supplied by the shell. Endpoint policy
//! (including the game's own page exception) remains with the shell.
use std::net::{Ipv4Addr, Ipv6Addr};

pub(super) fn valid(address: &str) -> bool {
    if address.len() > 320 || !address.is_ascii() {
        return false;
    }
    let Some(authority) = address
        .strip_prefix("http://")
        .or_else(|| address.strip_prefix("https://"))
    else {
        return false;
    };
    let Some((host, port)) = authority.rsplit_once(':') else {
        return false;
    };
    if port.starts_with('0')
        || !port.bytes().all(|b| b.is_ascii_digit())
        || port.parse::<u16>().ok().filter(|p| *p != 0).is_none()
    {
        return false;
    }
    if let Some(ip) = host.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
        let Ok(parsed) = ip.parse::<Ipv6Addr>() else {
            return false;
        };
        // URL serialization uses hex groups even for IPv4-mapped IPv6.
        return if parsed.to_ipv4_mapped().is_some() {
            ip.strip_prefix("::ffff:")
                .and_then(|tail| tail.split_once(':'))
                .is_some_and(|(a, b)| {
                    [a, b].iter().all(|group| {
                        !group.is_empty()
                            && (group.len() == 1 || !group.starts_with('0'))
                            && group
                                .bytes()
                                .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
                    })
                })
        } else {
            ip == parsed.to_string()
        };
    }
    if host.is_empty()
        || host.ends_with('.')
        || !host.bytes().any(|b| b.is_ascii_alphanumeric())
        || !host
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b".-_".contains(&b))
    {
        return false;
    }
    let last = host.rsplit('.').next().unwrap_or_default();
    // URL hosts ending in a number are IPv4, including hexadecimal spellings.
    if last.bytes().all(|b| b.is_ascii_digit())
        || last
            .strip_prefix("0x")
            .is_some_and(|s| s.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        return host.parse::<Ipv4Addr>().is_ok();
    }
    true
}
