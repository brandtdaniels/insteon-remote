//! Registers and removes the `iroh` route with the service, through its loopback port.
//!
//! The token comes from the caller (the binary reads `INSTEON_PLUGIN_TOKEN`) and is never logged.

use anyhow::{Context, Result, bail};
use std::net::SocketAddr;
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::TcpStream,
};

/// The route kind this transport registers.
pub const KIND: &str = "iroh";

/// `PUT /api/v1/routes/iroh` with the ticket. Registering again replaces the ticket in place.
pub async fn put(service: SocketAddr, token: &str, ticket: &str) -> Result<()> {
    let body = format!("{{\"ticket\":\"{ticket}\"}}");
    expect_2xx(request(service, "PUT", token, Some(&body)).await?)
}

/// `DELETE /api/v1/routes/iroh`, when the transport stops.
pub async fn delete(service: SocketAddr, token: &str) -> Result<()> {
    expect_2xx(request(service, "DELETE", token, None).await?)
}

fn expect_2xx(status: u16) -> Result<()> {
    if (200..300).contains(&status) {
        Ok(())
    } else {
        bail!("the service answered {status}")
    }
}

async fn request(
    service: SocketAddr,
    method: &str,
    token: &str,
    body: Option<&str>,
) -> Result<u16> {
    let mut tcp = TcpStream::connect(service)
        .await
        .context("can't reach the service")?;
    let body = body.unwrap_or("");
    let head = format!(
        "{method} /api/v1/routes/{KIND} HTTP/1.1\r\nHost: {service}\r\nAuthorization: Bearer {token}\r\n\
         X-Insteon-Request: 1\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    tcp.write_all(head.as_bytes()).await?;
    tcp.write_all(body.as_bytes()).await?;
    let mut response = Vec::new();
    tcp.read_to_end(&mut response).await?;
    let line = String::from_utf8_lossy(&response);
    let status = line
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .context("no HTTP status")?;
    Ok(status)
}
