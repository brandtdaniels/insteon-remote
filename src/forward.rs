//! Byte forwarding between iroh streams and TCP, both ways.

use crate::ALPN;
use anyhow::Result;
use iroh::{
    Endpoint, EndpointAddr,
    endpoint::{Connection, RecvStream, SendStream},
};
use std::{net::SocketAddr, sync::Arc, time::Duration};
use tokio::{
    io::AsyncWriteExt,
    net::{TcpListener, TcpStream},
    sync::Mutex,
};

/// Copies one stream pair and one TCP connection into each other until both directions end.
/// Each direction's end is passed on: EOF on QUIC shuts down TCP's write side, and EOF on
/// TCP finishes the QUIC send stream.
pub async fn splice(mut send: SendStream, mut recv: RecvStream, tcp: TcpStream) {
    let (mut tcp_read, mut tcp_write) = tcp.into_split();
    let inbound = async {
        let _ = tokio::io::copy(&mut recv, &mut tcp_write).await;
        let _ = tcp_write.shutdown().await;
    };
    let outbound = async {
        match tokio::io::copy(&mut tcp_read, &mut send).await {
            Ok(_) => {
                let _ = send.finish();
            }
            Err(_) => {
                let _ = send.reset(1u32.into());
            }
        }
    };
    tokio::join!(inbound, outbound);
}

/// The home side: accepts connections and turns each stream into a TCP connection to
/// `service`. A stream whose TCP connection can't be made is reset, and the next is served.
/// Returns when the endpoint closes.
pub async fn serve(endpoint: Endpoint, service: SocketAddr) {
    while let Some(incoming) = endpoint.accept().await {
        tokio::spawn(async move {
            let Ok(connection) = incoming.await else {
                return;
            };
            if connection.alpn() != ALPN {
                return;
            }
            while let Ok((mut send, recv)) = connection.accept_bi().await {
                tokio::spawn(async move {
                    match TcpStream::connect(service).await {
                        Ok(tcp) => splice(send, recv, tcp).await,
                        Err(_) => {
                            let _ = send.reset(2u32.into());
                        }
                    }
                });
            }
        });
    }
}

/// How long the client side waits for the home endpoint before it gives up on this path,
/// so a client tries its next route instead of hanging.
pub const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);

/// The client side: each TCP connection accepted on `listener` becomes one stream to `home`.
/// One iroh connection is shared and made again when it has closed.
pub async fn dial(endpoint: Endpoint, home: EndpointAddr, listener: TcpListener) -> Result<()> {
    let shared: Arc<Mutex<Option<Connection>>> = Arc::new(Mutex::new(None));
    loop {
        let (tcp, _) = listener.accept().await?;
        let (endpoint, home, shared) = (endpoint.clone(), home.clone(), shared.clone());
        tokio::spawn(async move {
            let Ok((send, recv)) = open(&endpoint, &home, &shared).await else {
                return;
            };
            splice(send, recv, tcp).await;
        });
    }
}

async fn open(
    endpoint: &Endpoint,
    home: &EndpointAddr,
    shared: &Mutex<Option<Connection>>,
) -> Result<(SendStream, RecvStream)> {
    let mut guard = shared.lock().await;
    if let Some(connection) = guard.as_ref()
        && connection.close_reason().is_none()
        && let Ok(pair) = connection.open_bi().await
    {
        return Ok(pair);
    }
    let connection =
        tokio::time::timeout(CONNECT_TIMEOUT, endpoint.connect(home.clone(), ALPN)).await??;
    let pair = connection.open_bi().await?;
    *guard = Some(connection);
    Ok(pair)
}
