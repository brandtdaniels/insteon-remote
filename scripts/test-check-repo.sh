#!/usr/bin/env bash
# Shows that scripts/check-repo.sh refuses each way Insteon knowledge could get into the transport.
# Each case changes a fresh copy of the tracked files.
set -euo pipefail
cd "$(dirname "$0")/.."

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
failed=0

fresh() {
  rm -rf "$scratch/repo"
  mkdir "$scratch/repo"
  git ls-files -z | xargs -0 tar -cf - -- | tar -xf - -C "$scratch/repo"
  git -C "$scratch/repo" init -q
  git -C "$scratch/repo" add -A
}

refuses() { # NAME MESSAGE FILE LINE
  local output
  fresh
  printf '%s\n' "$4" >> "$scratch/repo/$3"
  git -C "$scratch/repo" add -A
  if output="$("$scratch/repo/scripts/check-repo.sh" 2>&1)" || ! grep -qF -- "$2" <<< "$output"; then
    echo "not refused: $1" >&2
    failed=1
  fi
}

fresh
"$scratch/repo/scripts/check-repo.sh" > /dev/null || { echo "the unchanged copy fails" >&2; exit 1; }

refuses "an API path" "calls only /api/v1/routes/" src/forward.rs '// GET /api/v1/devices'
refuses "an API path with no first slash" "calls only /api/v1/routes/" apple/Sources/InsteonIrohTunnel/Forwarding.swift 'let p = "api/v1/devices"'
refuses "a use of safari/" "reaches into safari/" src/lib.rs '#[path = "../safari/src/http.rs"] mod http;'
refuses "HTTP outside the registration" "Only src/register.rs writes HTTP" src/forward.rs '// Idempotency-Key'
refuses "a device word" "names an Insteon device" src/main.rs '// turn the dimmer off'
refuses "a device address" "an Insteon device address" apple/Sources/InsteonIrohTunnel/Forwarding.swift '// 1A.2B.3C'
refuses "a client type" "more of InsteonClient" apple/Sources/InsteonIrohTunnel/Forwarding.swift 'let c: ClientConnection? = nil'
refuses "a route type" "more of InsteonClient" apple/Sources/InsteonIrohTunnel/Forwarding.swift 'let r: any RouteOpening'
refuses "an import" "imports only Foundation" apple/Sources/InsteonIrohTunnel/Forwarding.swift 'import InsteonCore'
refuses "a crate" "Cargo.toml adds a dependency" Cargo.toml $'[target.\'cfg(unix)\'.dependencies] # more\n  libc = "0.2"'
refuses "a renamed crate" "Cargo.toml adds a dependency" Cargo.toml $'[build-dependencies]\ntokio2 = { package = "libc", version = "0.2" }'
refuses "a Swift package" "apple/Package.swift adds a dependency" apple/Package.swift '// .product(name: "InsteonCore", package: "swift-insteon")'

[ "$failed" -eq 0 ] && echo "The repository check refuses every case."
exit "$failed"
