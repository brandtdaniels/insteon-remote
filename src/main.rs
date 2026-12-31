//! `insteon-transport-iroh serve` runs beside the service on the home computer.
//! `insteon-transport-iroh dial` is a client stand-in: a local port that reaches the service over iroh.

use anyhow::{Context, Result, bail};
use insteon_transport_iroh::{ALPN, forward, keyfile, register, ticket};
use iroh::{Endpoint, RelayMap, RelayMode, RelayUrl, endpoint::presets};
use std::{net::SocketAddr, path::PathBuf, time::Duration};
use tokio::net::TcpListener;

const USAGE: &str = "usage:
  insteon-transport-iroh serve --key FILE [--service 127.0.0.1:8080] [--relay URL]...
  insteon-transport-iroh dial --ticket TICKET [--listen 127.0.0.1:8181] [--relay URL]...

serve registers the iroh route with the service when INSTEON_PLUGIN_TOKEN is set, and removes
it when stopped. Without --relay, n0's public relays and address lookup are used.";

#[tokio::main]
async fn main() -> Result<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let Some(command) = args.first() else {
        bail!("{USAGE}")
    };
    let mut service: SocketAddr = "127.0.0.1:8080".parse()?;
    let mut listen: SocketAddr = "127.0.0.1:8181".parse()?;
    let (mut key, mut ticket_text, mut relays) =
        (None::<PathBuf>, None::<String>, Vec::<RelayUrl>::new());
    let mut rest = args[1..].iter();
    while let Some(flag) = rest.next() {
        let value = rest
            .next()
            .with_context(|| format!("{flag} needs a value\n{USAGE}"))?;
        match flag.as_str() {
            "--service" => service = value.parse().context("--service is an address and port")?,
            "--listen" => listen = value.parse().context("--listen is an address and port")?,
            "--key" => key = Some(value.into()),
            "--ticket" => ticket_text = Some(value.clone()),
            "--relay" => relays.push(value.parse().context("--relay is a URL")?),
            _ => bail!("unknown option {flag}\n{USAGE}"),
        }
    }
    match command.as_str() {
        "serve" => serve(service, key.context("serve needs --key")?, relays).await,
        "dial" => dial(listen, ticket_text.context("dial needs --ticket")?, relays).await,
        _ => bail!("{USAGE}"),
    }
}

async fn endpoint(
    secret: Option<iroh::SecretKey>,
    relays: Vec<RelayUrl>,
    accept: bool,
) -> Result<Endpoint> {
    let mut builder = if relays.is_empty() {
        Endpoint::builder(presets::N0)
    } else {
        Endpoint::builder(presets::Minimal)
            .relay_mode(RelayMode::Custom(RelayMap::from_iter(relays)))
    };
    if let Some(secret) = secret {
        builder = builder.secret_key(secret);
    }
    if accept {
        builder = builder.alpns(vec![ALPN.to_vec()]);
    }
    Ok(builder.bind().await?)
}

async fn serve(service: SocketAddr, key: PathBuf, relays: Vec<RelayUrl>) -> Result<()> {
    if !service.ip().is_loopback() {
        bail!("--service must be a loopback address");
    }
    let endpoint = endpoint(Some(keyfile::load_or_create(&key)?), relays, true).await?;
    let _ = tokio::time::timeout(Duration::from_secs(30), endpoint.online()).await;
    let token = std::env::var("INSTEON_PLUGIN_TOKEN")
        .ok()
        .filter(|t| !t.is_empty());
    let mut current = ticket::encode(&endpoint.addr());
    println!("endpoint {}", endpoint.id());
    println!("ticket {current}");
    let mut registered = String::new();
    if let Some(token) = &token {
        register::keep(service, token, &current, &mut registered)
            .await
            .context("registering the iroh route")?;
        eprintln!("registered the iroh route");
    }
    let forwarding = tokio::spawn(forward::serve(
        endpoint.clone(),
        service,
        forward::Limits::default(),
    ));
    let mut check = tokio::time::interval(Duration::from_secs(60));
    loop {
        tokio::select! {
            _ = tokio::signal::ctrl_c() => break,
            _ = sigterm() => break,
            _ = check.tick() => {
                let next = ticket::encode(&endpoint.addr());
                if next != current {
                    current = next;
                    println!("ticket {current}");
                }
                if let Some(token) = &token
                    && let Err(e) = register::keep(service, token, &current, &mut registered).await { eprintln!("re-registering failed: {e}"); }
            }
        }
    }
    if let Some(token) = &token
        && let Err(e) = register::delete(service, token).await
    {
        eprintln!("removing the route failed: {e}");
    }
    forwarding.abort();
    endpoint.close().await;
    Ok(())
}

async fn sigterm() {
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        .expect("signal handler");
    term.recv().await;
}

async fn dial(listen: SocketAddr, ticket_text: String, relays: Vec<RelayUrl>) -> Result<()> {
    if !listen.ip().is_loopback() {
        bail!("--listen must be a loopback address");
    }
    let home = ticket::decode(&ticket_text)?;
    let endpoint = endpoint(None, relays, false).await?;
    let listener = TcpListener::bind(listen).await?;
    eprintln!("forwarding http://{listen} to {}", home.id);
    forward::dial(endpoint, home, listener).await
}
