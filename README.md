# insteon-remote

Remote access to an Insteon service, with no VPN and no relay run by the maintainer. This repository
holds the pieces that are not Swift, and the one Swift package that links iroh. The rest of the Swift
side lives in [swift-insteon](https://github.com/brandtdaniels/swift-insteon).

## What is here

- **`insteon-transport-iroh`** (Rust, iroh 1.7): runs beside `insteon-server`. `serve` carries
  iroh streams to the server's loopback port and registers an `iroh` route; `dial` listens on a
  loopback port and carries each connection to the home endpoint. Bytes are forwarded and HTTP is
  never read, so the server's authentication, scopes, idempotency keys and event streams apply as
  they do on the LAN.
- **`safari/`**: test pages that dial a ticket from a phone's browser, with no app to install. See
  [safari/README.md](safari/README.md).
- **`apple/`** (Swift, IrohLib 1.2.0, which holds iroh 1.7): the library `InsteonIrohTunnel`. Its
  `IrohTunnel` is the tunnel that swift-insteon's `IrohRouteOpener` asks for a local address. It dials
  a ticket, listens on a port of 127.0.0.1 and carries each connection as one stream. It needs macOS
  14.5 or iOS 17.5, the lowest that IrohLib supports.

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

The ticket lists the home computer's direct addresses, its LAN addresses among them, and any client
with a token can read it. Its UDP port is new on each start, so the ticket changes then. The key file
keeps the endpoint id, so an older ticket still connects through its relay.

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

The Apple package needs a Mac and a checkout of swift-insteon that has `IrohTunneling`, beside this
repository or named by `SWIFT_INSTEON_PATH`. CI doesn't build it.

    cd apple
    swift test
    INSTEON_TRANSPORT_IROH="$PWD/../target/release/insteon-transport-iroh" swift test

The second run also goes through the Rust transport and n0's public relay, with a stand-in service.

`serve` reads `INSTEON_PLUGIN_TOKEN` and `--key FILE` (created with mode 0600; a readable key file
is refused). Without a token it prints the ticket and serves only.

## Limits

The ticket is not a secret, and authentication is the service's own, so `serve` can't tell its owner
from a stranger. It bounds what either one can use of the home computer:

| Limit | Value | Past it |
| --- | --- | --- |
| iroh connections | 16 | The connection idle for longest is closed for the new one. With none idle, the new one is refused, or closed if the last place went during its handshake. |
| Handshakes at once | 16 | Another is refused. From 8 under way, a sender first proves that it receives at its address. |
| Time for a handshake | 10 seconds | The connection is dropped. |
| Streams open on one connection | 32 | The next stream waits. `InsteonIrohTunnel` gives up on it after half a second. |
| Streams carried for one connection | 16 | The stream is reset. |
| Streams open on all connections | 24 | The stream is reset, and nothing of it reaches the service. |
| One-way streams | 0 | None opens. |
| Bytes of one connection not yet taken | 4 MiB | The sender waits. |
| A client making no room for more of an answer | 30 seconds | The stream is reset. A client that reads a large answer at less than about 5 KB/s is one. |

One connection can't take all the places by itself, but two can. Each stream is one connection to the service, which takes 32 at once, so 8 stay free for the LAN.
A stranger who has the ticket can still hold the limits full and keep the owner from connecting over
iroh. A stream is over when the service ends its answer, so a request that stops partway lasts only
until the service's own idle timeout closes it.

## Run it under a supervisor

`deploy/` has a launchd plist and a systemd user unit for `serve`, so it restarts after a crash and
starts again with the computer. Install the binary as `~/.local/bin/insteon-transport-iroh`. Put the
`routes` token in `~/.config/insteon/transport.env`, mode 600, as `INSTEON_PLUGIN_TOKEN=...`; neither
file in `deploy/` holds it. For launchd, copy the plist to `~/Library/LaunchAgents/`, replace `YOU`,
then `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/insteon-transport-iroh.plist`. A launchd
user agent runs only while you are logged in. For systemd, follow the steps at the top of the unit
file. The computer must not sleep.

## Unverified

No run has shown a direct (non-relay) path from another network, a change of network during a
connection, sustained throughput through a relay, or `InsteonIrohTunnel` on an iPhone: it compiles
for iOS and its tests run on a Mac.

## Conventions

[AGENTS.md](AGENTS.md) says how to work here, and `scripts/check-repo.sh` checks what a script can. A
value nobody has checked is marked unverified.
