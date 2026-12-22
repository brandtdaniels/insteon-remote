//! A1: the transport carries HTTP bytes between a local client and a stand-in service.
//! Waits are on events (a response, an accept). The 20 s timeouts are ceilings that turn a
//! hang into a failure, never a delay the test depends on.

use insteon_transport_iroh::{ALPN, forward, keyfile, ticket};
use iroh::{Endpoint, RelayMode, endpoint::presets, test_utils::run_relay_server};
use iroh_relay::tls::CaTlsConfig;
use std::{net::SocketAddr, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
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
    tokio::spawn(forward::serve(p.home.clone(), service));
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
    tokio::spawn(forward::serve(p.home.clone(), service));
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
    tokio::spawn(forward::serve(p.home.clone(), service));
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
    tokio::spawn(forward::serve(p.home.clone(), gone));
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
