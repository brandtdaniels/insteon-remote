//! The transport carries HTTP bytes between a local client and a stand-in service.
//! Waits are on events (a response, an accept). The 20 s timeouts are ceilings that turn a
//! hang into a failure, never a delay the test depends on.

use insteon_transport_iroh::{ALPN, forward, forward::Limits, keyfile, ticket};
use iroh::{
    Endpoint, RelayMode,
    endpoint::{ConnectOptions, Connection, QuicTransportConfig, RecvStream, SendStream, presets},
    test_utils::run_relay_server,
};
use iroh_relay::tls::CaTlsConfig;
use std::{net::SocketAddr, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::mpsc,
};

const CEILING: Duration = Duration::from_secs(20);

/// A stand-in service: reads until the client half-closes, then answers with what it read.
async fn echo_service() -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        loop {
            let (mut tcp, _) = listener.accept().await.unwrap();
            tokio::spawn(async move {
                let mut request = Vec::new();
                tcp.read_to_end(&mut request).await.unwrap();
                let reply = format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n",
                    request.len()
                );
                tcp.write_all(reply.as_bytes()).await.unwrap();
                tcp.write_all(&request).await.unwrap();
                tcp.shutdown().await.unwrap();
            });
        }
    });
    addr
}

struct Pair {
    _relay: iroh_relay::server::Server,
    home: Endpoint,
    client: Endpoint,
}

async fn pair() -> Pair {
    let (map, _url, relay) = run_relay_server().await.unwrap();
    let build = |accept: bool| {
        let mut b = Endpoint::builder(presets::Minimal)
            .relay_mode(RelayMode::Custom(map.clone()))
            .ca_tls_config(CaTlsConfig::insecure_skip_verify());
        if accept {
            b = b.alpns(vec![ALPN.to_vec()]);
        }
        b.bind()
    };
    let home = build(true).await.unwrap();
    let client = build(false).await.unwrap();
    tokio::time::timeout(CEILING, home.online())
        .await
        .expect("home reaches its relay");
    Pair {
        _relay: relay,
        home,
        client,
    }
}

/// Starts the client side on a free local port, dialing the home endpoint by its ticket.
async fn local_port(p: &Pair, ticket_text: &str) -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let home = ticket::decode(ticket_text).unwrap();
    tokio::spawn(forward::dial(p.client.clone(), home, listener));
    addr
}

async fn exchange(local: SocketAddr, request: &[u8]) -> Vec<u8> {
    let mut tcp = TcpStream::connect(local).await.unwrap();
    tcp.write_all(request).await.unwrap();
    tcp.shutdown().await.unwrap();
    let mut response = Vec::new();
    tcp.read_to_end(&mut response).await.unwrap();
    response
}

#[tokio::test]
async fn a_request_reaches_the_service_and_its_answer_comes_back() {
    let service = echo_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    let local = local_port(&p, &ticket::encode(&p.home.addr())).await;
    let request =
        b"GET /api/v1/health HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer abc.def\r\n\r\n";
    let response = tokio::time::timeout(CEILING, exchange(local, request))
        .await
        .unwrap();
    let text = String::from_utf8(response).unwrap();
    assert!(text.starts_with("HTTP/1.1 200 OK"));
    assert!(
        text.ends_with(std::str::from_utf8(request).unwrap()),
        "the service saw the bytes unchanged"
    );
}

#[tokio::test]
async fn several_connections_share_one_iroh_connection_and_stay_apart() {
    let service = echo_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    let local = local_port(&p, &ticket::encode(&p.home.addr())).await;
    let runs = (0..8).map(|i| {
        tokio::spawn(async move {
            let body = format!("request {i} ").repeat(500);
            let response = exchange(local, body.as_bytes()).await;
            assert!(String::from_utf8(response).unwrap().ends_with(&body));
        })
    });
    for run in runs {
        tokio::time::timeout(CEILING, run).await.unwrap().unwrap();
    }
}

#[tokio::test]
async fn a_ticket_with_only_the_relay_is_enough_to_connect() {
    let service = echo_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    let addr = p.home.addr();
    let relay_only = iroh::EndpointAddr::from_parts(
        addr.id,
        addr.relay_urls().cloned().map(iroh::TransportAddr::Relay),
    );
    let local = local_port(&p, &ticket::encode(&relay_only)).await;
    let response = tokio::time::timeout(CEILING, exchange(local, b"ping"))
        .await
        .unwrap();
    assert!(String::from_utf8(response).unwrap().ends_with("ping"));
}

#[tokio::test]
async fn when_the_service_is_down_the_stream_ends_and_the_transport_keeps_serving() {
    let p = pair().await;
    let gone = {
        let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
        l.local_addr().unwrap()
    };
    tokio::spawn(forward::serve(p.home.clone(), gone, Limits::default()));
    let local = local_port(&p, &ticket::encode(&p.home.addr())).await;
    let mut tcp = TcpStream::connect(local).await.unwrap();
    tcp.write_all(b"GET / HTTP/1.1\r\n\r\n").await.unwrap();
    let mut response = Vec::new();
    let _ = tokio::time::timeout(CEILING, tcp.read_to_end(&mut response))
        .await
        .expect("the stream ends");
    assert!(
        response.is_empty(),
        "nothing answers for a service that isn't there"
    );
}

#[test]
fn a_ticket_round_trips_and_fits_a_pairing_document() {
    let id = iroh::SecretKey::generate().public();
    let addr = iroh::EndpointAddr::from_parts(
        id,
        [
            iroh::TransportAddr::Relay(
                "https://use1-1.relay.n0.iroh-canary.iroh.link./"
                    .parse()
                    .unwrap(),
            ),
            iroh::TransportAddr::Ip("192.0.2.10:51820".parse().unwrap()),
            iroh::TransportAddr::Ip("[2001:db8::10]:51820".parse().unwrap()),
        ],
    );
    let text = ticket::encode(&addr);
    assert!(text.len() < 300, "ticket is {} characters", text.len());
    assert_eq!(ticket::decode(&text).unwrap(), addr);
    println!("ticket ({} chars): {text}", text.len());
}

#[test]
fn a_ticket_of_another_format_is_refused() {
    assert!(ticket::decode("iroh2:abc").is_err());
    assert!(ticket::decode("iroh1:not-a-key").is_err());
    assert!(ticket::decode("iroh1:has space").is_err());
}

#[test]
fn the_key_file_keeps_the_endpoint_id_and_refuses_a_readable_file() {
    use std::os::unix::fs::PermissionsExt;
    let dir = std::env::temp_dir().join(format!("iroh-key-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("key");
    let _ = std::fs::remove_file(&path);
    let first = keyfile::load_or_create(&path).unwrap();
    assert_eq!(
        std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
        0o600
    );
    assert_eq!(
        keyfile::load_or_create(&path).unwrap().public(),
        first.public()
    );
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
    assert!(keyfile::load_or_create(&path).is_err());
    std::fs::remove_dir_all(&dir).unwrap();
}

#[tokio::test]
async fn a_home_endpoint_that_is_gone_fails_the_connection_within_the_connect_timeout() {
    let p = pair().await;
    let addr = p.home.addr();
    p.home.close().await;
    let local = local_port(&p, &ticket::encode(&addr)).await;
    let mut tcp = TcpStream::connect(local).await.unwrap();
    tcp.write_all(b"GET / HTTP/1.1\r\n\r\n").await.unwrap();
    let mut response = Vec::new();
    let ceiling = forward::CONNECT_TIMEOUT + Duration::from_secs(5);
    tokio::time::timeout(ceiling, tcp.read_to_end(&mut response))
        .await
        .expect("the local connection closes")
        .ok();
    assert!(response.is_empty());
}

/// Like [`echo_service`], and says when it has taken a connection, so a test knows that the
/// home side carries the stream.
async fn watched_service() -> (SocketAddr, mpsc::UnboundedReceiver<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let (taken, taken_events) = mpsc::unbounded_channel();
    tokio::spawn(async move {
        loop {
            let (mut tcp, _) = listener.accept().await.unwrap();
            let _ = taken.send(());
            tokio::spawn(async move {
                let mut request = Vec::new();
                tcp.read_to_end(&mut request).await.unwrap();
                tcp.write_all(&request).await.unwrap();
                tcp.shutdown().await.unwrap();
            });
        }
    });
    (addr, taken_events)
}

/// A client's own iroh connection to the home side, or `None` when it is refused.
async fn connect(p: &Pair) -> Option<Connection> {
    p.client.connect(p.home.addr(), ALPN).await.ok()
}

/// Sends `request` on a stream of its own and reads the answer: empty when the home side
/// refuses the stream.
async fn ask(connection: &Connection, request: &[u8]) -> Vec<u8> {
    let Ok((mut send, mut recv)) = connection.open_bi().await else {
        return Vec::new();
    };
    let _ = send.write_all(request).await;
    let _ = send.finish();
    recv.read_to_end(1024).await.unwrap_or_default()
}

/// Opens a stream and sends part of a request, so it stays open.
async fn hold(connection: &Connection) -> (SendStream, RecvStream) {
    let (mut send, recv) = connection.open_bi().await.unwrap();
    send.write_all(b"held").await.unwrap();
    (send, recv)
}

async fn answer((mut send, mut recv): (SendStream, RecvStream)) -> Vec<u8> {
    send.finish().unwrap();
    recv.read_to_end(1024).await.unwrap()
}

/// Connects and asks until the home side serves it. Each try ends on the home side's answer.
async fn served(p: &Pair) -> Connection {
    loop {
        if let Some(connection) = connect(p).await
            && ask(&connection, b"ping").await == b"ping"
        {
            return connection;
        }
    }
}

#[tokio::test]
async fn at_the_connection_limit_an_idle_connection_gives_way_to_a_new_one() {
    let (service, _taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        connections: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let first = served(&p).await;
        let _second = served(&p).await;
        first.closed().await;
    })
    .await
    .expect("the idle connection is closed for the new one");
}

#[tokio::test]
async fn at_the_connection_limit_a_busy_connection_keeps_its_place() {
    let (service, mut taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        connections: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let first = connect(&p).await.unwrap();
        let held = hold(&first).await;
        taken.recv().await.unwrap();
        assert!(
            connect(&p).await.is_none(),
            "a client learns at once, so it can try another route"
        );
        assert_eq!(answer(held).await, b"held");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_stream_over_the_total_is_reset_and_one_is_served_again_when_another_ends() {
    let (service, mut taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        streams: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        let held = hold(&connection).await;
        taken.recv().await.unwrap();
        assert!(ask(&connection, b"ping").await.is_empty());
        let other = connect(&p).await.unwrap();
        assert!(ask(&other, b"ping").await.is_empty(), "the total is of all");
        assert_eq!(answer(held).await, b"held");
        while ask(&connection, b"ping").await != b"ping" {}
        taken.recv().await.unwrap();
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_connection_opens_no_more_streams_than_its_limit() {
    let (service, mut taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        streams_per_connection: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        // The home side's limit reaches the client with the stream's answer at the latest.
        assert_eq!(ask(&connection, b"ping").await, b"ping");
        taken.recv().await.unwrap();
        let held = hold(&connection).await;
        taken.recv().await.unwrap();
        tokio::select! {
            biased;
            _ = connection.open_bi() => panic!("a second stream opened"),
            () = std::future::ready(()) => {}
        }
        assert_eq!(answer(held).await, b"held");
        assert_eq!(ask(&connection, b"ping").await, b"ping");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_handshake_over_its_time_is_dropped() {
    let (service, _taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        handshake: Duration::ZERO,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        if let Some(connection) = connect(&p).await {
            connection.closed().await;
        }
    })
    .await
    .expect("the connection ends");
}

/// Takes one connection, reads its first bytes and closes it, as a service does with a request
/// that stops partway. Later connections are echoed.
async fn closing_service() -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (mut first, _) = listener.accept().await.unwrap();
        first.read_exact(&mut [0; 4]).await.unwrap();
        drop(first);
        loop {
            let (mut tcp, _) = listener.accept().await.unwrap();
            let mut request = Vec::new();
            tcp.read_to_end(&mut request).await.unwrap();
            tcp.write_all(&request).await.unwrap();
        }
    });
    addr
}

#[tokio::test]
async fn a_stream_the_service_closes_gives_its_place_up_though_the_client_never_finishes() {
    let service = closing_service().await;
    let p = pair().await;
    let limits = Limits {
        streams: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        let (_send, mut recv) = hold(&connection).await;
        let _ = recv.read_to_end(1024).await;
        while ask(&connection, b"ping").await != b"ping" {}
    })
    .await
    .expect("the place is given up");
}

#[tokio::test]
async fn a_connection_opens_no_one_way_streams() {
    let (service, _taken) = watched_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        assert_eq!(ask(&connection, b"ping").await, b"ping");
        tokio::select! {
            biased;
            _ = connection.open_uni() => panic!("a one-way stream opened"),
            () = std::future::ready(()) => {}
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_client_that_fails_its_handshake_takes_no_ones_place() {
    let (service, _taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        connections: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let first = served(&p).await;
        assert!(p.client.connect(p.home.addr(), b"other/1").await.is_err());
        assert_eq!(ask(&first, b"ping").await, b"ping");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_client_that_must_show_its_address_first_is_still_served() {
    let (service, _taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        retry_after: 0,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.expect("it connects");
        assert_eq!(ask(&connection, b"ping").await, b"ping");
    })
    .await
    .unwrap();
}

/// Answers every request with more than a small window takes.
async fn wordy_service() -> SocketAddr {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        loop {
            let (mut tcp, _) = listener.accept().await.unwrap();
            tokio::spawn(async move {
                let mut request = [0; 4];
                tcp.read_exact(&mut request).await.unwrap();
                let size = if &request == b"ping" { 4 } else { 64 * 1024 };
                let _ = tcp.write_all(&request.repeat(size / 4)).await;
            });
        }
    });
    addr
}

#[tokio::test]
async fn a_client_that_never_reads_its_answer_gives_its_place_up() {
    let service = wordy_service().await;
    let p = pair().await;
    let limits = Limits {
        streams: 1,
        stalled: Duration::ZERO,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let narrow = QuicTransportConfig::builder()
            .stream_receive_window(16u32.into())
            .build();
        let options = ConnectOptions::new().with_transport_config(narrow);
        let stuck = p
            .client
            .connect_with_opts(p.home.addr(), ALPN, options)
            .await
            .unwrap()
            .await
            .unwrap();
        let (mut send, _recv) = stuck.open_bi().await.unwrap();
        send.write_all(b"more").await.unwrap();
        let other = connect(&p).await.unwrap();
        while ask(&other, b"ping").await != b"ping" {}
    })
    .await
    .expect("the place is given up");
}

#[tokio::test]
async fn long_lived_streams_leave_a_connection_room_for_short_ones() {
    let (service, mut taken) = watched_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        let mut held = Vec::new();
        for _ in 0..14 {
            held.push(hold(&connection).await);
            taken.recv().await.unwrap();
        }
        for _ in 0..8 {
            assert_eq!(ask(&connection, b"ping").await, b"ping");
        }
    })
    .await
    .expect("short streams still open");
}

/// Keeps its first connection open and says nothing on it, as a service with a quiet event
/// stream does. Later connections are echoed.
async fn quiet_service() -> (SocketAddr, mpsc::UnboundedReceiver<()>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let (taken, taken_events) = mpsc::unbounded_channel();
    tokio::spawn(async move {
        let _quiet = listener.accept().await.unwrap();
        let _ = taken.send(());
        loop {
            let (mut tcp, _) = listener.accept().await.unwrap();
            let mut request = Vec::new();
            tcp.read_to_end(&mut request).await.unwrap();
            tcp.write_all(&request).await.unwrap();
        }
    });
    (addr, taken_events)
}

#[tokio::test]
async fn a_stream_its_client_gives_up_frees_its_place_while_the_service_is_quiet() {
    let (service, mut taken) = quiet_service().await;
    let p = pair().await;
    let limits = Limits {
        streams: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        let (_send, mut recv) = hold(&connection).await;
        taken.recv().await.unwrap();
        recv.stop(0u32.into()).unwrap();
        while ask(&connection, b"ping").await != b"ping" {}
    })
    .await
    .expect("the place is given up");
}

#[tokio::test]
async fn an_early_answer_reaches_a_dial_client_that_is_still_sending() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let service = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (mut tcp, _) = listener.accept().await.unwrap();
        tcp.read_exact(&mut [0; 4]).await.unwrap();
        tcp.write_all(b"too large").await.unwrap();
        tcp.shutdown().await.unwrap();
        // Closing with bytes unread would reset the connection, and the answer could be lost
        // before the home side had it.
        let _ = tokio::io::copy(&mut tcp, &mut tokio::io::sink()).await;
    });
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    let local = local_port(&p, &ticket::encode(&p.home.addr())).await;
    tokio::time::timeout(CEILING, async {
        let tcp = TcpStream::connect(local).await.unwrap();
        let (mut read, mut write) = tcp.into_split();
        let upload = tokio::spawn(async move {
            let sent = write.write_all(&vec![b'x'; 16 * 1024 * 1024]).await;
            let _ = write.shutdown().await;
            (sent, write)
        });
        let mut response = Vec::new();
        read.read_to_end(&mut response).await.unwrap();
        assert_eq!(response, b"too large");
        upload.await.unwrap().0.expect("the whole request is taken");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_dial_client_sees_a_reset_stream_as_broken_not_as_an_answer_that_ended() {
    let (service, _taken) = watched_service().await;
    let p = pair().await;
    // With no places the home side resets every stream.
    let limits = Limits {
        streams: 0,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    let local = local_port(&p, &ticket::encode(&p.home.addr())).await;
    tokio::time::timeout(CEILING, async {
        let mut tcp = TcpStream::connect(local).await.unwrap();
        tcp.write_all(b"ping").await.unwrap();
        let mut response = Vec::new();
        assert!(tcp.read_to_end(&mut response).await.is_err());
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn one_connection_cannot_hold_every_place() {
    let (service, mut taken) = watched_service().await;
    let p = pair().await;
    let limits = Limits {
        streams: 2,
        held_per_connection: 1,
        ..Limits::default()
    };
    tokio::spawn(forward::serve(p.home.clone(), service, limits));
    tokio::time::timeout(CEILING, async {
        let greedy = connect(&p).await.unwrap();
        let _held = hold(&greedy).await;
        taken.recv().await.unwrap();
        assert!(ask(&greedy, b"ping").await.is_empty(), "over its share");
        let owner = connect(&p).await.unwrap();
        assert_eq!(ask(&owner, b"ping").await, b"ping");
    })
    .await
    .unwrap();
}

/// Takes one connection and says whether what it read came to an orderly end.
async fn ending_service() -> (SocketAddr, mpsc::UnboundedReceiver<bool>) {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let (ended, endings) = mpsc::unbounded_channel();
    tokio::spawn(async move {
        let (mut tcp, _) = listener.accept().await.unwrap();
        tcp.read_exact(&mut [0; 4]).await.unwrap();
        let _ = ended.send(true);
        let _ = ended.send(tcp.read_to_end(&mut Vec::new()).await.is_ok());
    });
    (addr, endings)
}

#[tokio::test]
async fn a_request_that_breaks_partway_reaches_the_service_as_broken() {
    let (service, mut endings) = ending_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        let (mut send, _recv) = hold(&connection).await;
        endings.recv().await.unwrap();
        send.reset(1u32.into()).unwrap();
        assert!(!endings.recv().await.unwrap(), "it looked whole");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn a_request_whose_client_gives_up_the_answer_first_reaches_the_service_as_broken() {
    let (service, mut endings) = ending_service().await;
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    tokio::time::timeout(CEILING, async {
        let connection = connect(&p).await.unwrap();
        let (_send, mut recv) = hold(&connection).await;
        endings.recv().await.unwrap();
        recv.stop(1u32.into()).unwrap();
        assert!(!endings.recv().await.unwrap(), "it looked whole");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn an_answer_the_service_resets_does_not_reach_a_dial_client_as_whole() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let service = listener.local_addr().unwrap();
    tokio::spawn(async move {
        let (mut tcp, _) = listener.accept().await.unwrap();
        tcp.read_exact(&mut [0; 4]).await.unwrap();
        tcp.peek(&mut [0; 1]).await.unwrap();
        tcp.write_all(b"part of an ans").await.unwrap();
        tcp.set_zero_linger().unwrap();
    });
    let p = pair().await;
    tokio::spawn(forward::serve(p.home.clone(), service, Limits::default()));
    let local = local_port(&p, &ticket::encode(&p.home.addr())).await;
    tokio::time::timeout(CEILING, async {
        let tcp = TcpStream::connect(local).await.unwrap();
        let (mut read, mut write) = tcp.into_split();
        let upload = tokio::spawn(async move {
            let _ = write.write_all(&vec![b'x'; 16 * 1024 * 1024]).await;
            write
        });
        assert!(read.read_to_end(&mut Vec::new()).await.is_err());
        upload.await.unwrap();
    })
    .await
    .unwrap();
}
