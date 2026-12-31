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

/// Registers `ticket` unless `registered` already is it. A registration that fails empties
/// `registered`, so the next call sends again: the service may have stored the ticket and lost
/// the answer.
pub async fn keep(
    service: SocketAddr,
    token: &str,
    ticket: &str,
    registered: &mut String,
) -> Result<()> {
    if registered != ticket {
        registered.clear();
        put(service, token, ticket).await?;
        ticket.clone_into(registered);
    }
    Ok(())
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

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::TcpListener;

    /// Answers one request with each status in turn, and counts the requests.
    async fn service(statuses: &'static [u16]) -> (SocketAddr, tokio::task::JoinHandle<usize>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let address = listener.local_addr().unwrap();
        let served = tokio::spawn(async move {
            for status in statuses {
                let (mut tcp, _) = listener.accept().await.unwrap();
                let mut request = Vec::new();
                while !request.ends_with(b"}") {
                    let mut chunk = [0; 512];
                    let read = tcp.read(&mut chunk).await.unwrap();
                    assert!(read > 0, "the request stopped early");
                    request.extend_from_slice(&chunk[..read]);
                }
                let answer = format!("HTTP/1.1 {status} -\r\nContent-Length: 0\r\n\r\n");
                tcp.write_all(answer.as_bytes()).await.unwrap();
            }
            statuses.len()
        });
        (address, served)
    }

    #[tokio::test]
    async fn a_failed_registration_is_tried_again_and_a_kept_one_is_not_resent() {
        let (address, served) = service(&[503, 200]).await;
        let mut registered = String::from("old");

        assert!(
            keep(address, "token", "new", &mut registered)
                .await
                .is_err()
        );
        assert_eq!(registered, "");
        keep(address, "token", "new", &mut registered)
            .await
            .unwrap();
        assert_eq!(registered, "new");
        // The service has stopped answering, so a request here would fail.
        assert_eq!(served.await.unwrap(), 2);
        keep(address, "token", "new", &mut registered)
            .await
            .unwrap();
    }
}
