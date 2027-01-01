# Working in insteon-remote

Read the [README](README.md) first: it says what is here and holds the contract with swift-insteon.
These instructions are for any agent. `CLAUDE.md` only points here.

A decision that outlives its pull request gets a record in [docs/adr](docs/adr/README.md), in the
same pull request.

## Purpose

A person reaches their Insteon service from outside the home with no VPN, no network setup and no
relay run by the maintainer. A pull request's Why section says what goes wrong without the change.

## What this repository knows

- **It carries bytes.** The transport never reads HTTP and knows no Insteon device, command or
  message; `scripts/check-repo.sh` holds `src/` and `apple/` to that. The test pages in `safari/`
  name the service's API, so nothing else depends on them. Authentication, scopes, idempotency and event streams are the service's own, in
  [swift-insteon](https://github.com/brandtdaniels/swift-insteon). A rule about those goes there.
- **The contract is the README's table:** the ALPN `insteon/http/1`, the `iroh1` ticket, the `iroh`
  route and the `routes` scope token. Changing a value breaks deployed clients, so it needs a new
  version of that value and a matching swift-insteon change, named in the pull request.
- **The token and the key file are secrets.** Neither appears in output, errors or a test's data.
  The transport asks for the `routes` scope and nothing wider. The ticket is not a secret.
- **The service stays on loopback.** `serve` forwards only to a loopback address, and `dial` listens
  only on one.
- **Nothing resends a request.** After a lost answer the outcome is unknown, so the caller reads the
  state before it decides.

## Tests

- Write the failing test first. A test states behavior and waits on an event, never on time; a
  timeout is only a ceiling that turns a hang into a failure.
- Tests run a relay of their own and use invented tickets, tokens and services. They don't show that a
  real network, phone or device works: say which of those a person checked, on which commit, and
  mark the rest unverified.
- A pull request needs a hardware test when it can change whether a request reaches the service or
  what a device is told. It stays a draft until the test ran on its head commit.

## Docs

- A doc says what the repository is now. Reports, results, plans and one-time instructions go in a
  pull request, not a file. `scripts/check-repo.sh` lists the Markdown files allowed and refuses a date.

## Before pushing

CI runs the same commands. Say which ones you couldn't run; never report one as passing that didn't.

    scripts/check-repo.sh origin/main
    scripts/test-check-repo.sh
    cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked
    (cd safari && cargo fmt --check)
    scripts/build-safari.sh
    (cd apple && swift test)

CI has no Mac, so the last one runs only where somebody runs it.

`scripts/check-repo.sh` holds the rules on dashes, attribution lines, private details in the
instructions, the contract's values, the
shared ticket file, pinned actions and what the transport may
know and depend on. `scripts/test-check-repo.sh` shows that the last one refuses. When a rule can be checked, add it there instead of here.

## Pull requests

- One logical change per commit. `scripts/check-commits.sh` refuses one that an AI tool authored or
  is credited in. In a clone that hasn't had it, run `scripts/check-commits.sh --setup`. Where a
  tool or a hook asks for an agent's identity, the check wins.
- Open a draft from `.github/pull_request_template.md`. The Why job holds its shape.
- Review the diff before marking it ready, and check each finding against the head commit. Fix
  what holds in the same pull request or the next one.
- Never force-push a branch under review; add a commit. Pull requests are squashed into main.
