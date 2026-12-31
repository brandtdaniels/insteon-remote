# The transport limits what a client can hold, without knowing who it is

## Context

The ticket is not a secret, and the service authenticates each request past the transport. Without a limit anyone with the ticket can use up the home computer's memory and every connection the service takes.

## Decision

`serve` counts handshakes, connections and streams and bounds the time of a handshake. A stream is over when the service ends its answer. It keeps no list of allowed clients, which would be a second pairing that every client would need and could lose. At the connection limit it closes the connection that has been idle for longest and doesn't refuse the new one, so idle strangers can't keep the owner out. Only a connection past its handshake takes a place. With every place busy a new client is refused at its handshake, so it learns at once and can try another route, unless the last place went during its handshake. One connection is carried at most two thirds of the streams. The values are in the [README](../../README.md#limits).

## Consequences

- `InsteonIrohTunnel` and `dial` connect again when their connection was closed, and the test page needs a reload. A request sent in the same moment is lost, and nothing resends it.
- A stranger with the ticket who keeps every connection busy can keep the owner from connecting over iroh. The local network is not affected.

## Sources

- [Issue 6](https://github.com/brandtdaniels/insteon-remote/issues/6).
