# A phone is tested from a web page, with no app to install

## Context

Remote control had to be tried on a phone without installing an app.

## Decision

`safari/` holds test pages that dial a ticket from the phone's browser. They are test pages, not the product's interface.

## Consequences

- A browser can't send UDP, so every path from these pages is a relay.
- Safari refuses relay URLs that end in a dot, so a web client strips it.

## Sources

- safari/README.md and the README.
- [#1](https://github.com/brandtdaniels/insteon-remote/pull/1)
