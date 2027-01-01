#!/usr/bin/env bash
# The repository's rules that a script can hold. Prints every problem, then fails if there was one.
#
#   scripts/check-repo.sh [BASE]
#
# With BASE, such as origin/main, it also checks the commits since BASE, up to COMMITS_HEAD or HEAD.
# The backquotes below are Markdown's, not a command's.
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "$0")/.."

failed=0
problem() { echo "$1" >&2; failed=1; }

# The em dash and en dash as bytes, so this file holds neither.
em=$'\xe2\x80\x94' en=$'\xe2\x80\x93'
if git grep -nIF -e "$em" -e "$en"; then problem "An em dash or en dash is in the lines above."; fi

if [ "$(cat CLAUDE.md)" != "@AGENTS.md" ]; then
  problem "CLAUDE.md holds only the line @AGENTS.md: instructions go in AGENTS.md, which any agent reads."
fi

# A doc says what the repository is now, so a dated report or a one-time plan has no file here.
docs="$(git ls-files '*.md' '*.markdown' '*.rst' '*.adoc' '*.txt' | grep -vxE '(safari/)?README\.md|AGENTS\.md|CLAUDE\.md|\.github/pull_request_template\.md|docs/adr/(README|[0-9]{4}-[a-z0-9-]+)\.md' || true)"
if [ -n "$docs" ]; then
  echo "$docs" >&2
  problem "The docs above aren't in the allowed list. Put lasting facts in a README and results in the pull request."
fi
if git grep -nE '\b20[0-9]{2}-[01][0-9]-[0-3][0-9]\b' -- '*.md'; then
  problem "A doc above holds a date: it says what the repository is now, not what happened when."
fi

if git grep -nE '\bObjectives?([^-[:alnum:]_]|$)' -- '*.md' '.github/*'; then
  problem "A line above names a project objective, which changes as work finishes: say what goes wrong instead."
fi

# The repository is public, and its rules hold for anyone: the instructions and decision records
# name no person, home or device. The owner's name is read from the first commit, so no file says it.
instructions=(AGENTS.md CLAUDE.md docs/adr)
if git grep -nE -e '\b[0-9A-Fa-f]{2}\.[0-9A-Fa-f]{2}\.[0-9A-Fa-f]{2}\b' -e '(/Users/|/home/)[A-Za-z0-9._-]+|(^|[^A-Za-z0-9_])~/[A-Za-z0-9_.]' \
  -e '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}' -- "${instructions[@]}"; then
  problem "A line above names a device, home folder or email: say it as a rule that holds for anyone."
fi
# A shallow clone has no first commit to read, and a name of one word is a login.
if [ "$(git rev-parse --is-shallow-repository)" = false ] && owner="$(git log --first-parent --max-parents=0 --format=%an HEAD 2> /dev/null)"; then
  read -ra words <<< "$owner"
  if [ "${#words[@]}" -gt 1 ]; then
    for word in "${words[@]}"; do
      if [ "${#word}" -gt 2 ] && git grep -nwF -e "$word" -- "${instructions[@]}"; then
        problem "A line above holds the owner's name: say it as a rule that holds for anyone."
      fi
    done
  fi
fi

if ! cmp -s src/ticket.rs safari/src/ticket.rs; then
  problem "safari/src/ticket.rs differs from src/ticket.rs: copy the transport's file over it."
fi

# The contract with swift-insteon: the README's table and both crates say the same values.
contract() { # VALUE FILE...
  local value="$1" file; shift
  for file in "$@"; do
    grep -qF -- "$value" "$file" || problem "$file lacks $value, which the contract in README.md fixes."
  done
}
contract 'insteon/http/1`' README.md
contract 'ALPN: &[u8] = b"insteon/http/1";' src/lib.rs safari/src/lib.rs
contract 'Data("insteon/http/1".utf8)' apple/Sources/InsteonIrohTunnel/IrohHomeEndpoint.swift
contract '`iroh1:<' README.md
contract 'PREFIX: &str = "iroh1:";' src/ticket.rs
contract 'at most 1024 bytes' README.md
contract 'MAX_LEN: usize = 1024;' src/ticket.rs
contract 'PUT /api/v1/routes/iroh`' README.md
contract 'KIND: &str = "iroh";' src/register.rs
contract '/api/v1/routes/{KIND} ' src/register.rs
contract '`X-Insteon-Request: 1`' README.md
contract 'X-Insteon-Request: 1\r\n' src/register.rs

# The transport carries bytes: the Rust in src/ and the Swift in apple/ know no Insteon device,
# command or message. safari/ holds test pages, which may name the service's API, so nothing
# outside safari/ may depend on it.
product=(src apple/Sources)

held() { # MESSAGE GIT_GREP_ARGUMENTS...
  local message="$1"; shift
  if git grep -nE "$@"; then problem "$message"; fi
}

# The only API the transport calls is the one that registers its route, with or without a first slash.
if git grep -noE '(^|[^A-Za-z0-9_.-])/?api/v[0-9][A-Za-z0-9_{}./-]*' -- "${product[@]}" | grep -vE 'api/v1/routes/'; then
  problem "The transport calls only /api/v1/routes/: another API path belongs to swift-insteon."
fi
if git grep -nF safari -- "${product[@]}" tests Cargo.toml apple/Package.swift; then
  problem "A line above reaches into safari/, whose test pages the transport can't depend on."
fi
held "Only src/register.rs writes HTTP: everything else forwards bytes without reading them." \
  -i 'Authorization|Bearer |Content-Length|Content-Type|Idempotency|X-Insteon' -- "${product[@]}" ':!src/register.rs'
held "A line above names an Insteon device, link or message, which the transport knows nothing of." \
  -i 'all-?link|modem|dimmer|keypad|thermostat|sprinkler|\bhub ?(2|pro)\b|\bscenes?\b' -- "${product[@]}"
held "A line above holds an Insteon device address." \
  '\b[0-9A-F]{2}\.[0-9A-F]{2}\.[0-9A-F]{2}\b' -- "${product[@]}"

# InsteonClient is there for the tunnel's protocol and its ticket. Its other types act on the
# service, and Swift can't import two types alone, so each other one is named. Comments may name them.
others='ClientConnection|ClientEvents?|ClientPairing|ConnectionCalls|ConnectionError|ConnectionEvents'
others+='|ConnectionPath(Error)?|InMemorySecretStore|IrohRouteOpener|LocalHubPath|PairingStore|PathFailure'
others+='|RouteOpening|SecretStore|(Device|Scene|Service)[A-Z][A-Za-z]*'
if git ls-files -z -- apple/Sources | xargs -0 awk -v others="(^|[^A-Za-z0-9_])($others)([^A-Za-z0-9_]|\$)" \
  '{ code = $0; sub(/\/\/.*/, "", code) } code ~ others { print FILENAME ":" FNR ":" $0; found = 1 } END { exit !found }'; then
  problem "A line above uses more of InsteonClient than IrohTunneling and IrohTicket."
fi

# A new dependency or import is how knowledge gets in, so each one is named here.
if grep -E '^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*((public|package|internal|private|fileprivate)[[:space:]]+)?import[[:space:]]' -r apple/Sources \
  | grep -vE 'import (Foundation|InsteonClient|IrohLib|Network)$'; then
  problem "The Swift tunnel imports only Foundation, InsteonClient, IrohLib and Network."
fi
# Cargo reads its own manifest, so a renamed crate or another way of writing the table counts too.
metadata="$(cargo metadata --no-deps --format-version 1)"
crates="$(python3 -c 'import json, sys
for package in json.load(sys.stdin)["packages"]:
    for dependency in package["dependencies"]:
        print(dependency["name"])' <<< "$metadata")"
if grep -vxE 'anyhow|iroh|iroh-relay|tokio' <<< "$crates"; then
  problem "Cargo.toml adds a dependency above: the transport depends only on anyhow, iroh, iroh-relay and tokio."
fi
entries="$(grep -oE '\.(package|product)\([^)]*\)?' apple/Package.swift)"
if grep -vxF -e '.package(url: "https://github.com/n0-computer/iroh-ffi", exact: "1.2.0")' \
  -e '.package(path: swiftInsteon)' -e '.product(name: "IrohLib", package: "iroh-ffi")' \
  -e '.product(name: "InsteonClient", package: "swift-insteon")' <<< "$entries"; then
  problem "apple/Package.swift adds a dependency above: it takes only IrohLib and InsteonClient."
fi

# A tag can move, so an action is pinned to a commit and an image to a digest.
if git grep -nE '^[^#]*uses:' -- '.github/workflows/*.yml' '.github/workflows/*.yaml' \
  | grep -vE 'uses:[[:space:]]*[^[:space:]#]+@([0-9a-f]{40}|sha256:[0-9a-f]{64})([[:space:]]|$)'; then
  problem "An action above isn't pinned to a commit or a digest."
fi

if [ $# -gt 0 ]; then
  head="${COMMITS_HEAD:-HEAD}"
  scripts/check-commits.sh "$1" "$head" || problem "The commits above are refused by scripts/check-commits.sh."
  # Assigned first, so a BASE git can't find stops the script.
  commits="$(git rev-list --no-merges "$1..$head")"
  for commit in $commits; do
    message="$(git log -1 --format=%B "$commit")"
    if grep -qF -e "$em" -e "$en" <<< "$message"; then
      problem "The message of commit ${commit:0:12} has an em dash or en dash."
    fi
  done
fi

[ "$failed" -eq 0 ] && echo "The repository checks pass."
exit "$failed"
