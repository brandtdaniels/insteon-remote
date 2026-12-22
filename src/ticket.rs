//! The route ticket: how a pairing document says where the home endpoint is.
//!
//! `iroh1:<endpoint id in z-base-32>[,r=<relay url>]*[,i=<ip:port>]*`. Printable ASCII with no
//! spaces, as the service requires of a ticket. The ticket isn't a secret: the endpoint id is a
//! public key, and the client token still guards every request. `iroh1` versions the format, so
//! a client can skip a ticket it doesn't know.

use anyhow::{Context, Result, bail};
use iroh::{EndpointAddr, EndpointId, RelayUrl, TransportAddr};
use std::net::SocketAddr;

const PREFIX: &str = "iroh1:";

/// The longest ticket the service accepts.
pub const MAX_LEN: usize = 1024;

/// Writes the ticket for an endpoint address: its id, then its relays, then its direct addresses.
pub fn encode(addr: &EndpointAddr) -> String {
    let mut out = format!("{PREFIX}{}", addr.id.to_z32());
    for relay in addr.relay_urls() {
        out.push_str(",r=");
        out.push_str(&escape(relay.as_str()));
    }
    for ip in addr.ip_addrs() {
        out.push_str(",i=");
        out.push_str(&ip.to_string());
    }
    out
}

/// Reads a ticket. A ticket of another version, or one that breaks the format, is refused.
pub fn decode(ticket: &str) -> Result<EndpointAddr> {
    if ticket.len() > MAX_LEN || !ticket.bytes().all(|b| (0x21..=0x7e).contains(&b)) {
        bail!("a ticket is at most {MAX_LEN} printable ASCII characters without spaces");
    }
    let Some(rest) = ticket.strip_prefix(PREFIX) else {
        bail!("not an iroh1 ticket")
    };
    let mut parts = rest.split(',');
    let id = EndpointId::from_z32(parts.next().unwrap_or_default())
        .context("the endpoint id isn't one")?;
    let mut addrs = Vec::new();
    for part in parts {
        if let Some(url) = part.strip_prefix("r=") {
            let url: RelayUrl = unescape(url)?.parse().context("a relay isn't a URL")?;
            addrs.push(TransportAddr::Relay(url));
        } else if let Some(ip) = part.strip_prefix("i=") {
            let ip: SocketAddr = ip.parse().context("a direct address isn't one")?;
            addrs.push(TransportAddr::Ip(ip));
        } else {
            bail!("unknown ticket field");
        }
    }
    Ok(EndpointAddr::from_parts(id, addrs))
}

fn escape(s: &str) -> String {
    s.replace('%', "%25").replace(',', "%2C")
}

fn unescape(s: &str) -> Result<String> {
    let mut out = String::new();
    let mut chars = s.chars();
    while let Some(c) = chars.next() {
        if c == '%' {
            let code: String = chars.by_ref().take(2).collect();
            match code.as_str() {
                "25" => out.push('%'),
                "2C" | "2c" => out.push(','),
                _ => bail!("bad escape in ticket"),
            }
        } else {
            out.push(c);
        }
    }
    Ok(out)
}
