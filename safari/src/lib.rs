//! A throwaway iroh client for a web page. A browser can't send UDP, so every path is a relay.

use iroh::{
    Endpoint, EndpointAddr, RelayMap, RelayMode, RelayUrl, TransportAddr,
    endpoint::{Connection, presets},
};
use n0_future::time::{Duration, timeout};
use wasm_bindgen::prelude::*;

mod http;
// The page reads tickets and never writes one; the file is the transport's, whole.
#[allow(dead_code)]
mod ticket;

const ALPN: &[u8] = b"insteon/http/1";

fn js(e: impl std::fmt::Display) -> JsError {
    JsError::new(&format!("{e:#}"))
}

#[wasm_bindgen]
pub struct Probe {
    endpoint: Endpoint,
    connection: Connection,
}

/// Starts an endpoint and connects it to the ticket's.
#[wasm_bindgen]
pub async fn dial(text: String) -> Result<Probe, JsError> {
    let home = ticket::decode(text.trim()).map_err(js)?;
    let relays = home
        .relay_urls()
        .map(undotted)
        .collect::<anyhow::Result<Vec<_>>>()
        .map_err(js)?;
    let home = EndpointAddr::from_parts(home.id, relays.iter().cloned().map(TransportAddr::Relay));
    let endpoint = Endpoint::builder(presets::Minimal)
        .relay_mode(RelayMode::Custom(RelayMap::from_iter(relays)))
        .bind()
        .await
        .map_err(js)?;
    let connecting = timeout(Duration::from_secs(20), endpoint.connect(home, ALPN)).await;
    let connection = connecting
        .map_err(|_| js("connecting timed out after 20 s"))?
        .map_err(js)?;
    Ok(Probe {
        endpoint,
        connection,
    })
}

/// n0's relay names end in a dot, and WebKit refuses to connect to a host written that way.
fn undotted(relay: &RelayUrl) -> anyhow::Result<RelayUrl> {
    Ok(relay.as_str().replacen("./", "/", 1).parse()?)
}

#[wasm_bindgen]
impl Probe {
    /// One GET on its own stream. Gives the body of a 200, or fails.
    pub async fn get(&self, path: String) -> Result<String, JsError> {
        timeout(Duration::from_secs(10), request(&self.connection, &path))
            .await
            .map_err(|_| js("no answer in 10 s"))?
            .map_err(js)
    }

    /// One request to the service on its own stream. An empty token, key or body is left out.
    /// Gives `{"status":..,"replayed":..,"body":".."}`, whatever the status. A failure after the
    /// request was written means the outcome is unknown, so the caller must not send it again.
    pub async fn request(
        &self,
        method: String,
        path: String,
        token: String,
        key: String,
        body: String,
    ) -> Result<String, JsError> {
        let text = http::request(&method, &path, &token, &key, &body).map_err(js)?;
        let bytes = timeout(Duration::from_secs(30), exchange(&self.connection, &text))
            .await
            .map_err(|_| js("no answer in 30 s"))?
            .map_err(js)?;
        http::answer(&bytes).map_err(js)
    }

    /// The kind of the path in use, never its address.
    pub fn path(&self) -> String {
        self.connection
            .paths()
            .iter()
            .find(|p| p.is_selected())
            .map(|p| if p.is_relay() { "relay" } else { "direct" })
            .unwrap_or("unknown")
            .into()
    }

    pub async fn close(self) {
        self.connection.close(0u32.into(), b"done");
        self.endpoint.close().await;
    }
}

/// Keeps the sending side open until the answer is in: a server may drop a request whose client
/// half-closed, and `Connection: close` ends the answer.
async fn exchange(connection: &Connection, text: &str) -> anyhow::Result<Vec<u8>> {
    let (mut send, mut recv) = connection.open_bi().await?;
    send.write_all(text.as_bytes()).await?;
    let bytes = recv.read_to_end(1 << 20).await?;
    let _ = send.finish();
    Ok(bytes)
}

async fn request(connection: &Connection, path: &str) -> anyhow::Result<String> {
    let (mut send, mut recv) = connection.open_bi().await?;
    send.write_all(
        format!("GET {path} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n").as_bytes(),
    )
    .await?;
    send.finish()?;
    let bytes = recv.read_to_end(65536).await?;
    let text = String::from_utf8_lossy(&bytes);
    let (head, body) = text
        .split_once("\r\n\r\n")
        .ok_or_else(|| anyhow::anyhow!("the answer wasn't HTTP"))?;
    let status = head.lines().next().unwrap_or_default();
    anyhow::ensure!(
        status.split(' ').nth(1) == Some("200"),
        "the server answered {status}"
    );
    Ok(body.trim().to_string())
}

/// Sends iroh's own log to the browser console, for `?log`.
#[wasm_bindgen]
pub fn log() {
    wasm_tracing::set_as_global_default();
}
