# insteon-remote

Remote access to an Insteon service, with no VPN and no relay run by the maintainer. This repository
holds the pieces that are not Swift. The Swift side lives in
[swift-insteon](https://github.com/brandtdaniels/swift-insteon).

## What is here

- **`insteon-transport-iroh`** (Rust, iroh 1.7): runs beside `insteon-server`. `serve` carries
  iroh streams to the server's loopback port and registers an `iroh` route; `dial` listens on a
  loopback port and carries each connection to the home endpoint. Bytes are forwarded and HTTP is
  never read, so the server's authentication, scopes, idempotency keys and event streams apply as
  they do on the LAN.
- `docs/spike-report.md`: what was built and measured. `docs/TETHER-TEST.md`: how to dial from a
  second network.

Planned here: the Safari (WebAssembly) test page, and the Apple tunnel that links IrohLib for the
app.

## The contract with swift-insteon

Either side can change without the other while these hold.

| Piece | Value |
| --- | --- |
| Protocol name (ALPN) | `insteon/http/1`: one iroh bidirectional stream per HTTP connection, bytes forwarded as is |
| Route kind | `iroh`, registered with `PUT /api/v1/routes/iroh` and removed with `DELETE` |
| Ticket | `iroh1:<endpoint id, z-base-32>[,r=<relay URL>]*[,i=<ip:port>]*`, printable ASCII, at most 1024 bytes, `%2C` and `%25` escapes. Read by `IrohTicket` in swift-insteon's `InsteonClient` |
| Token | a `routes` scope client (`insteon-server pair --scope routes`): reads and registers routes, sends no commands. It can still replace any route, so keep it secret |
| Header | `X-Insteon-Request: 1` on route writes |

The ticket is not a secret: the endpoint id is a public key and the client token guards every
request. Relay URLs that end in a dot, such as `https://usw1-1.relay.n0.iroh.link./`, are refused by
Safari's engine, so a web client strips the dot.

## Relays

n0's public relays are free and documented for development and hobby use, with rate limits and no
SLA. The transport also takes `--relay URL` (more than once) for a relay you run yourself. No paid
relay is used.

## Build and test

    cargo build --release
    cargo test --locked
    cargo clippy --all-targets --locked -- -D warnings
    scripts/build-safari.sh

`rust-toolchain.toml` pins the Rust version, and CI runs these on each pull request.

`serve` reads `INSTEON_PLUGIN_TOKEN` and `--key FILE` (created with mode 0600; a readable key file
is refused). Without a token it prints the ticket and serves only.

## Status

Verified: forwarding, route registration against a real `insteon-server`, a Rust and a Swift
client on one Mac, and a Safari page on an iPhone over cellular through the relay (stand-in
service). Not verified: a direct (non-relay) path from another network, a Wi-Fi to cellular
switch, and sustained relayed throughput.

## Conventions

[AGENTS.md](AGENTS.md) says how to work here, and `scripts/check-repo.sh` checks what a script can. A
value nobody has checked is marked unverified.

`safari/` holds a throwaway Safari test page that dials a ticket through iroh's relay. See `safari/README.md`.
