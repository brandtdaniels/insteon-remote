# Spike: insteon-transport-iroh (A1 to A3)

Date: 2026-12-21. Local only: no repository, nothing pushed, no real Insteon data. Invented
addresses (192.0.2.0/24, 10.255.255.1) and device address 1A.2B.3C. iroh 1.7.0, Rust 1.97,
insteon-server from swift-insteon main at 22279e0, built in the swift:6.3.3 Linux image.

## Verdict

The transport works against the real service. Every answer through iroh matched the answer
on the LAN, the route registers itself and leaves when stopped, and a pairing document with
the iroh route is 487 bytes, well inside a QR code. What remains unproven needs a Mac and a
phone: the Swift client side (A4) and real networks through n0's relays (A5).

## What it is

One Rust binary, about 15 MB stripped (22 MB unstripped) on Linux x86_64.

- `serve --key FILE [--service 127.0.0.1:8080] [--relay URL]...` runs beside the service.
  It accepts iroh connections with ALPN `insteon/http/1` and turns each bidirectional stream
  into one TCP connection to the service's loopback port, copying bytes both ways and passing
  half-closes on. It never reads HTTP. With `INSTEON_PLUGIN_TOKEN` set it registers route kind
  `iroh` on start, re-registers when its address changes (checked each minute) and removes the
  route on SIGTERM or Ctrl-C. Without `--relay` it uses n0's public relays and address lookup;
  `--relay` gives a relay the user runs.
- `dial --ticket TICKET [--listen 127.0.0.1:8181]` is a client stand-in: a local port that
  reaches the service over iroh. A connection to a home endpoint that is gone fails after 5 s,
  so a client moves to its next route.
- The key file is created 0600 and refused if others can read it, so the endpoint id stays the
  same across restarts.

## Ticket

`iroh1:<endpoint id, z-base-32>[,r=<relay url>]*[,i=<ip:port>]*`, printable ASCII without
spaces, as the service requires. Measured: 120 characters with a local relay and two direct
addresses; 150 with an n0-style relay URL and an IPv6 address. The `iroh1` prefix versions it.

Two findings:
- Direct addresses (the home computer's LAN and container addresses) are in the ticket, which
  any `read` client can list. Not secret, but worth a line in the privacy notes, or an option to
  leave them out (the relay and address lookup are enough to connect; tested: a relay-only
  ticket connects).
- The UDP port is new on each restart, so the ticket changes each time; the endpoint id and
  relay don't, so an old ticket still connects through the relay. A fixed `--port` option would
  keep tickets stable.

## A1: loopback proof (cargo test, 8 tests, about 5 s)

Two endpoints and iroh's test relay in one process, a stand-in service that echoes the request.

| Given / When / Then | Test |
| --- | --- |
| A request through iroh reaches the service unchanged and its answer comes back | `a_request_reaches_the_service_and_its_answer_comes_back` |
| 8 parallel connections share one iroh connection and stay apart | `several_connections_share_one_iroh_connection_and_stay_apart` |
| A ticket with only the relay connects | `a_ticket_with_only_the_relay_is_enough_to_connect` |
| The service is down: the stream ends empty and the transport keeps serving | `when_the_service_is_down_the_stream_ends_and_the_transport_keeps_serving` |
| The home endpoint is gone: the local connection closes within the connect timeout | `a_home_endpoint_that_is_gone_fails_the_connection_within_the_connect_timeout` |
| A ticket round trips and is under 300 characters; other formats are refused | two ticket tests |
| The key file keeps the id, is 0600, and a readable file is refused | `the_key_file_keeps_the_endpoint_id_and_refuses_a_readable_file` |

Mutations: forwarding to the wrong port fails 3 tests; dropping the half-close to TCP fails 4.
The 20 s timeouts are ceilings that turn a hang into a failure; no test waits on time.

## A2: through the real insteon-server

The server ran with an unreachable Hub address, so it served from saved state, plus iroh's
relay binary in dev mode on 127.0.0.1:3340. Same request, LAN port and iroh port:

| Request | LAN | iroh |
| --- | --- | --- |
| `GET /api/v1/health`, control token | 200, `starting`, `hubUnreachable` | identical |
| `GET /api/v1/devices` | 200 | 200 |
| No credential | 401 | 401 |
| Wrong token | `authenticationFailed` | identical |
| Read token sends a command | `forbidden`, `sent: false` | identical |
| Command to an unknown device, with `Idempotency-Key` | 404 `unknownDevice`, `sent: false` | identical |
| Events with another run's `Last-Event-ID` | `gap` with `otherRun`, then `modemUnavailable` | identical |
| Events: dial side killed, restarted, resumed with the last id | | `: connected`, no gap, nothing missed |
| Median of 20 health reads (same machine) | 1.2 ms | 1.6 ms |

Not shown: an `Idempotency-Key` replay of a command that was sent, which needs a modem that
answers. The transport forwards bytes, so it's the service's own behaviour either way, but no
run has shown it through iroh.

## A3: route registration and the pairing document

- On start with an `admin` token: `PUT /api/v1/routes/iroh` succeeded, and `GET /api/v1/routes`
  listed it. On SIGTERM: the route was removed and the list was empty again.
- A restart with the same key file kept the same endpoint id.
- `insteon-server pair --name Phone` listed `lan` then `iroh`: 487 bytes, against a QR limit of
  about 2,900.
- After the transport stopped, the LAN kept answering (200).
- No token appeared in the transport's output, the relay's log or the server's log.
- The transport holds an `admin` token. The narrow `routes` scope (approved in principle on
  Nov 25) is still needed before this runs on a real home computer.

## Not done here

- **A4, Swift client:** IrohLib ships for iOS and macOS arm64 only, so this needs a Mac: a small
  Swift tool, or InsteonClient's `RouteOpening` for `iroh`, that dials a ticket and serves a
  local port, like `dial` here.
- **A5, real networks:** n0's public relays aren't reachable from this sandbox, and a datacenter
  test proves little anyway. Run `serve` on the home computer and `dial` on a laptop tethered to
  a phone (or the app later), and measure time to first byte, relayed versus direct, and a
  Wi-Fi to cellular change.
- **A6, hardening:** pre-auth connection limits, a launchd plist and a systemd unit.

## Run it

```sh
cargo test
cargo build --release
INSTEON_PLUGIN_TOKEN=... target/release/insteon-transport-iroh serve --key ~/.config/insteon/iroh.key
target/release/insteon-transport-iroh dial --ticket 'iroh1:...'   # then use http://127.0.0.1:8181
```
