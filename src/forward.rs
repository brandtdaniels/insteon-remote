//! Byte forwarding between iroh streams and TCP, both ways.

use crate::ALPN;
use anyhow::Result;
use iroh::{
    Endpoint, EndpointAddr,
    endpoint::{Connection, QuicTransportConfig, RecvStream, SendStream},
};
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{Arc, PoisonError},
    time::Duration,
};
use tokio::{
    io::AsyncWriteExt,
    net::{TcpListener, TcpStream},
    sync::{Mutex, Semaphore},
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

/// What the home side takes from clients. It can't tell its owner from a stranger, because
/// authentication is the service's, so these bound what either one can use of the home computer.
#[derive(Clone, Copy, Debug)]
pub struct Limits {
    /// iroh connections at once, the ones still in their handshake included.
    pub connections: usize,
    /// How long a handshake may take.
    pub handshake: Duration,
    /// Streams one connection may have open at once. A client's next stream waits.
    pub streams_per_connection: u32,
    /// Streams of all connections at once, each one a connection to the service. Another is reset.
    pub streams: usize,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            connections: 16,
            handshake: Duration::from_secs(10),
            streams_per_connection: 16,
            // swift-insteon's listener takes 32 connections, so some stay free for the LAN.
            streams: 24,
        }
    }
}

/// The home side: accepts connections and turns each stream into a TCP connection to
/// `service`, within `limits`. A stream whose TCP connection can't be made is reset, and the
/// next is served. Returns when the endpoint closes.
pub async fn serve(endpoint: Endpoint, service: SocketAddr, limits: Limits) {
    let peers = Arc::new(Peers::default());
    let streams = Arc::new(Semaphore::new(limits.streams));
    // The stream limit is part of the handshake: a client keeps any credit it was given there.
    let transport = QuicTransportConfig::builder()
        .max_concurrent_bidi_streams(limits.streams_per_connection.into())
        .build();
    let config = Arc::new(
        endpoint
            .create_server_config_builder(vec![ALPN.to_vec()])
            .set_transport_config(transport)
            .build(),
    );
    while let Some(incoming) = endpoint.accept().await {
        let Some(peer) = Peers::admit(&peers, limits.connections) else {
            incoming.refuse();
            continue;
        };
        let Ok(accepting) = incoming.accept_with(config.clone()) else {
            continue;
        };
        let streams = streams.clone();
        tokio::spawn(async move {
            let Ok(Ok(connection)) = tokio::time::timeout(limits.handshake, accepting).await else {
                return;
            };
            if connection.alpn() != ALPN {
                return;
            }
            peer.connected(connection.clone());
            while let Ok((mut send, recv)) = connection.accept_bi().await {
                let Ok(permit) = streams.clone().try_acquire_owned() else {
                    let _ = send.reset(3u32.into());
                    continue;
                };
                let busy = peer.stream();
                tokio::spawn(async move {
                    let _held = (permit, busy);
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

/// The connections the home side holds, so a new one can be counted against the limit.
#[derive(Default)]
struct Peers(std::sync::Mutex<Table>);

#[derive(Default)]
struct Table {
    /// Counts up, to name each connection and to order the idle ones.
    count: u64,
    peers: HashMap<u64, Peer>,
}

struct Peer {
    /// `None` until the handshake ends.
    connection: Option<Connection>,
    streams: usize,
    idle_since: u64,
}

impl Peers {
    /// A place for one more connection. When all are taken, the connection that has had no
    /// stream for longest is closed to make one: its client connects again when it next needs
    /// to. `None` when each is busy or still in its handshake.
    fn admit(peers: &Arc<Self>, limit: usize) -> Option<Place> {
        let mut table = peers.table();
        if table.peers.len() >= limit {
            let idle = table
                .peers
                .iter()
                .filter(|(_, peer)| peer.connection.is_some() && peer.streams == 0)
                .min_by_key(|(_, peer)| peer.idle_since)
                .map(|(id, _)| *id)?;
            if let Some(connection) = table.peers.remove(&idle).and_then(|peer| peer.connection) {
                connection.close(1u32.into(), b"connection limit");
            }
        }
        table.count += 1;
        let id = table.count;
        let peer = Peer {
            connection: None,
            streams: 0,
            idle_since: id,
        };
        table.peers.insert(id, peer);
        Some(Place {
            peers: peers.clone(),
            id,
        })
    }

    fn table(&self) -> std::sync::MutexGuard<'_, Table> {
        // Nothing panics while it holds the lock, and the table stays usable if something does.
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// One connection's place among [`Peers`], given up when dropped.
struct Place {
    peers: Arc<Peers>,
    id: u64,
}

impl Place {
    fn connected(&self, connection: Connection) {
        if let Some(peer) = self.peers.table().peers.get_mut(&self.id) {
            peer.connection = Some(connection);
        }
    }

    /// Counts a stream, which keeps the connection from being closed for another until the
    /// returned guard is dropped.
    fn stream(&self) -> Busy {
        if let Some(peer) = self.peers.table().peers.get_mut(&self.id) {
            peer.streams += 1;
        }
        Busy {
            peers: self.peers.clone(),
            id: self.id,
        }
    }
}

impl Drop for Place {
    fn drop(&mut self) {
        self.peers.table().peers.remove(&self.id);
    }
}

struct Busy {
    peers: Arc<Peers>,
    id: u64,
}

impl Drop for Busy {
    fn drop(&mut self) {
        let mut table = self.peers.table();
        table.count += 1;
        let now = table.count;
        if let Some(peer) = table.peers.get_mut(&self.id) {
            peer.streams -= 1;
            peer.idle_since = now;
        }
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
