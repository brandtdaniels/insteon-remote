# The transport carries bytes and knows no Insteon

## Context

A transport that reads requests would repeat the service's authentication, scopes, idempotency and event rules, and could differ from them.

## Decision

The transport forwards each stream to a loopback port and never reads HTTP. It holds only a `routes` token, which sends no command. Nothing resends a request.

## Consequences

- The service behaves the same through the transport as on the local network.
- `scripts/check-repo.sh` holds the source to it.
- The ticket is not a secret. It lists the home computer's addresses, and any client with a token can read it.

## Sources

- README and AGENTS.md.
- [swift-insteon#160](https://github.com/brandtdaniels/swift-insteon/pull/160), [swift-insteon#235](https://github.com/brandtdaniels/swift-insteon/pull/235)
