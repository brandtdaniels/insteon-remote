# The iroh code lives apart from swift-insteon

## Context

Linking iroh adds Rust and a binary Swift dependency, and swift-insteon builds on Linux without either.

## Decision

The Rust transport, the Safari test pages and the Apple tunnel live here. swift-insteon reads the ticket and asks a tunnel for a local address. The contract table in the README is what both sides hold.

## Consequences

- A contract change needs a matching change in swift-insteon.
- CI has no Mac, so `apple/` is built and tested only where someone runs it.
- Agent rules are in `AGENTS.md`, with `scripts/check-repo.sh` and the Why job. There are no skills, and no CI workflow runs an agent.

## Sources

- [swift-insteon#244](https://github.com/brandtdaniels/swift-insteon/pull/244), [#8](https://github.com/brandtdaniels/insteon-remote/pull/8)
