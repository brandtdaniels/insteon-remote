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
    sync::{
        Arc, PoisonError,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::{Mutex, Semaphore},
};

/// Copies one stream pair and one TCP connection into each other until both directions end.
/// Each direction's end is passed on: EOF on QUIC shuts down TCP's write side, and EOF on
/// TCP finishes the QUIC send stream. A QUIC stream that breaks resets the TCP connection.
pub async fn splice(send: SendStream, recv: RecvStream, tcp: TcpStream) {
    copy(send, recv, tcp, None).await;
}

/// [`splice`], and with `stalled` as the home side runs it. There the stream is over once the
/// service has sent its last byte, whether or not the client has finished. It is reset when the
/// client takes nothing for `stalled`. After the last byte this waits for the client to have it,
/// so the connection isn't closed for another while the answer is on the way.
async fn copy(
    mut send: SendStream,
    mut recv: RecvStream,
    tcp: TcpStream,
    stalled: Option<Duration>,
) {
    let (mut tcp_read, mut tcp_write) = tcp.into_split();
    // Set when a write to the TCP side finds it reset. That takes the error with it, and a read
    // then comes to an end like any other.
    let reset = AtomicBool::new(false);
    // Set once the whole answer is queued for the client.
    let finished = AtomicBool::new(false);
    // Whether the stream held up: false once its bytes stop short of their end.
    let inbound = async {
        let mut buffer = vec![0; 8 * 1024];
        loop {
            match recv.read(&mut buffer).await {
                Ok(Some(read)) => {
                    if let Err(e) = tcp_write.write_all(&buffer[..read]).await {
                        if e.kind() == std::io::ErrorKind::ConnectionReset {
                            reset.store(true, Ordering::Relaxed);
                        }
                        // The home side's service stopped taking the request. Its answer may
                        // still be on the way. On the client side the local client is gone.
                        return stalled.is_some();
                    }
                }
                Ok(None) => {
                    let _ = tcp_write.shutdown().await;
                    return true;
                }
                // Left unended, so a part can't pass for a whole request or answer.
                Err(_) => return false,
            }
        }
    };
    // Whether the TCP side's bytes came to their end and were handed on.
    let outbound = async {
        let sent = match stalled {
            None => tokio::io::copy(&mut tcp_read, &mut send).await.map(drop),
            Some(limit) => {
                // Also ends when the client gives the stream up while the service is quiet.
                let given_up = send.stopped();
                tokio::select! {
                    sent = copy_unless_stalled(&mut tcp_read, &mut send, limit) => sent,
                    _ = given_up => Err(std::io::ErrorKind::ConnectionReset.into()),
                }
            }
        };
        match sent {
            Ok(()) if !reset.load(Ordering::Relaxed) => {
                let _ = send.finish();
                finished.store(true, Ordering::Relaxed);
                if stalled.is_some() {
                    // Ends once every byte is acknowledged, or the client has stopped or lost
                    // the stream. Until then the connection isn't idle, however slow it is.
                    let _ = send.stopped().await;
                }
                true
            }
            _ => {
                let _ = send.reset(1u32.into());
                // The home side may have answered and stopped reading. Closing a connection
                // with bytes unread would throw that answer away, so take the rest of them.
                if stalled.is_none() {
                    let _ = tokio::io::copy(&mut tcp_read, &mut tokio::io::sink()).await;
                }
                false
            }
        }
    };
    let whole = {
        tokio::pin!(inbound, outbound);
        tokio::select! {
            whole = &mut inbound => {
                // A finished answer is still delivered when the request breaks after it: a
                // reset now would throw away what is on the way.
                if whole || (stalled.is_some() && finished.load(Ordering::Relaxed)) {
                    outbound.await;
                }
                whole
            }
            // The home side ends here. An answer it had to reset leaves a request that may
            // be partway, which must not look whole to the service.
            answered = &mut outbound => match stalled {
                Some(_) => answered,
                None => inbound.await,
            },
        }
    };
    if !whole {
        // Dropping the stream would end it in good order, as if the request were whole.
        let _ = send.reset(1u32.into());
        // Closes with a reset: `forget` keeps the half from ending the stream in good order.
        let _ = tcp_write.as_ref().set_zero_linger();
        tcp_write.forget();
    }
}

/// Copies until `from` ends. Fails when `to` takes nothing for `limit`, however long `from` is
/// quiet.
async fn copy_unless_stalled(
    from: &mut (impl AsyncRead + Unpin),
    to: &mut SendStream,
    limit: Duration,
) -> std::io::Result<()> {
    let mut buffer = vec![0; 8 * 1024];
    loop {
        let read = from.read(&mut buffer).await?;
        if read == 0 {
            return Ok(());
        }
        let mut rest = &buffer[..read];
        while !rest.is_empty() {
            let written = tokio::time::timeout(limit, to.write(rest)).await??;
            rest = &rest[written..];
        }
    }
}

/// Bytes one connection may have sent that the home side hasn't taken yet.
const RECEIVE_WINDOW: u32 = 4 * 1024 * 1024;

/// What the home side takes from clients. It can't tell its owner from a stranger, because
/// authentication is the service's, so these bound what either one can use of the home computer.
#[derive(Clone, Copy, Debug)]
pub struct Limits {
    /// iroh connections at once, past their handshake.
    pub connections: usize,
    /// Handshakes at once. Another is refused.
    pub handshakes: usize,
    /// Handshakes under way from which a new one must first show that it receives at the
    /// address it sends from.
    pub retry_after: usize,
    /// How long a handshake may take.
    pub handshake: Duration,
    /// Streams one connection may have open at once. A client's next stream waits.
    pub streams_per_connection: u32,
    /// Streams one connection may have carried at once, so one client can't take them all.
    /// Another is reset.
    pub held_per_connection: usize,
    /// Streams of all connections at once, each one a connection to the service. Another is reset.
    pub streams: usize,
    /// How long the client may take none of an answer before its stream is reset.
    pub stalled: Duration,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            connections: 16,
            handshakes: 16,
            retry_after: 8,
            handshake: Duration::from_secs(10),
            // QUIC gives a client its next streams an eighth of this at a time, so it has to
            // be well over `streams`, or long-lived ones could use up what a client holds.
            streams_per_connection: 32,
            held_per_connection: 16,
            // swift-insteon's listener takes 32 connections, so some stay free for the LAN.
            streams: 24,
            stalled: Duration::from_secs(30),
        }
    }
}

/// The home side: accepts connections and turns each stream into a TCP connection to
/// `service`, within `limits`. A stream whose TCP connection can't be made is reset, and the
/// next is served. A stream is over when the service ends its answer, so a client that never
/// finishes its request doesn't keep a place. Returns when the endpoint closes.
pub async fn serve(endpoint: Endpoint, service: SocketAddr, limits: Limits) {
    let peers = Arc::new(Peers::default());
    let streams = Arc::new(Semaphore::new(limits.streams));
    let handshakes = Arc::new(Semaphore::new(limits.handshakes));
    // The stream limits are part of the handshake: a client keeps any credit it was given there.
    // Nothing here reads a one-way stream, and the window bounds what a connection can have waiting.
    let transport = QuicTransportConfig::builder()
        .max_concurrent_bidi_streams(limits.streams_per_connection.into())
        .max_concurrent_uni_streams(0u32.into())
        .receive_window(RECEIVE_WINDOW.into())
        .build();
    let config = Arc::new(
        endpoint
            .create_server_config_builder(vec![ALPN.to_vec()])
            .set_transport_config(transport)
            .build(),
    );
    while let Some(incoming) = endpoint.accept().await {
        // Refused before the handshake, so the client's connect fails and it can try another way.
        if !peers.has_room(limits.connections) {
            incoming.refuse();
            continue;
        }
        // Under load, a sender proves its address before it takes a place, so packets with a
        // made-up source can't take them all.
        let under_way = limits.handshakes - handshakes.available_permits();
        if under_way >= limits.retry_after && !incoming.remote_addr_validated() {
            let _ = incoming.retry();
            continue;
        }
        let Ok(handshaking) = handshakes.clone().try_acquire_owned() else {
            incoming.refuse();
            continue;
        };
        let Ok(accepting) = incoming.accept_with(config.clone()) else {
            continue;
        };
        let (peers, streams) = (peers.clone(), streams.clone());
        tokio::spawn(async move {
            let done = tokio::time::timeout(limits.handshake, accepting).await;
            drop(handshaking);
            let Ok(Ok(connection)) = done else {
                return;
            };
            if connection.alpn() != ALPN {
                return;
            }
            let Some(peer) = Peers::admit(&peers, limits.connections, connection.clone()) else {
                connection.close(1u32.into(), b"connection limit");
                return;
            };
            let share = Arc::new(Semaphore::new(limits.held_per_connection));
            while let Ok((mut send, recv)) = connection.accept_bi().await {
                let Ok(own) = share.clone().try_acquire_owned() else {
                    let _ = send.reset(3u32.into());
                    continue;
                };
                let Ok(permit) = streams.clone().try_acquire_owned() else {
                    let _ = send.reset(3u32.into());
                    continue;
                };
                // Closed for another: a stream that had already arrived goes no further.
                let Some(busy) = peer.stream() else {
                    break;
                };
                tokio::spawn(async move {
                    let _held = (own, permit, busy);
                    match TcpStream::connect(service).await {
                        Ok(tcp) => copy(send, recv, tcp, Some(limits.stalled)).await,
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
    connection: Connection,
    streams: usize,
    idle_since: u64,
}

impl Peers {
    /// A place for `connection`. When all are taken, the connection that has had no stream for
    /// longest is closed to make one: its client connects again when it next needs to. `None`
    /// when each is busy.
    fn admit(peers: &Arc<Self>, limit: usize, connection: Connection) -> Option<Place> {
        let mut table = peers.table();
        if table.peers.len() >= limit {
            let idle = table
                .peers
                .iter()
                .filter(|(_, peer)| peer.streams == 0)
                .min_by_key(|(_, peer)| peer.idle_since)
                .map(|(id, _)| *id)?;
            if let Some(peer) = table.peers.remove(&idle) {
                peer.connection.close(1u32.into(), b"connection limit");
            }
        }
        table.count += 1;
        let id = table.count;
        let peer = Peer {
            connection,
            streams: 0,
            idle_since: id,
        };
        table.peers.insert(id, peer);
        Some(Place {
            peers: peers.clone(),
            id,
        })
    }

    /// Whether a new connection could get a place now.
    fn has_room(&self, limit: usize) -> bool {
        let table = self.table();
        table.peers.len() < limit || table.peers.values().any(|peer| peer.streams == 0)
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
    /// Counts a stream, which keeps the connection from being closed for another until the
    /// returned guard is dropped. `None` when the connection has lost its place.
    fn stream(&self) -> Option<Busy> {
        self.peers.table().peers.get_mut(&self.id)?.streams += 1;
        Some(Busy {
            peers: self.peers.clone(),
            id: self.id,
        })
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
