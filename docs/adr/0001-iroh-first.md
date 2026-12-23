# iroh is the first remote transport

## Context

The service must be reachable from outside the home with no VPN, no network setup for the person, no relay run by the maintainer and no paid service.

## Decision

Remote access uses iroh. Tailscale is an optional route that may come later. A relay a person runs can replace the public ones.

## Consequences

- n0's public relays are documented for development and hobby use, with rate limits and no SLA.
- Unverified: a direct path from another network, a network change during a connection, and the tunnel on an iPhone.
- A Tailscale transport through an embedded library was looked at and not built.

## Sources

- The README's "Relays" and "Unverified".
- [#1](https://github.com/brandtdaniels/insteon-remote/pull/1), [#8](https://github.com/brandtdaniels/insteon-remote/pull/8)
- The choice of iroh over Tailscale and the constraints are the maintainer's.
