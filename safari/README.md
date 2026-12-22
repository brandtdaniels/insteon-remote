# Safari test page

A throwaway page that dials a ticket from a browser, for testing from a phone on cellular without
installing an app. A browser can't send UDP, so every path is a relay. See `safari/RESULTS.md`.
Build on a Mac: `rustup target add wasm32-unknown-unknown`, `rustup component add llvm-tools`, set
`CC_wasm32_unknown_unknown` to clang and `AR_wasm32_unknown_unknown` to Rust's `llvm-ar`, then
`cargo build --release --target wasm32-unknown-unknown` and `wasm-bindgen` 0.2.130 with
`--target web --no-typescript --out-dir web`. Serve `web/` plus a small file named `ping`, with
`@TICKET@` in `index.html` replaced by a ticket. `safari/src/ticket.rs` is a copy of `src/ticket.rs`.

`Cargo.lock` pins iroh 1.7.0, wasm-bindgen 0.2.130 and getrandom 0.2.17.

## Remote control page

`web/control.html` runs the whole remote control path against a real `insteon-server`. It checks that
no token is refused, that a `routes` token reads devices and can't send a command, and that a
`control` token can't change routes. Then it reads one on/off device, switches it once, repeats the
request with the same `Idempotency-Key`, puts the device back and reads it again. If a scope check
fails it never switches the device, and a request with no answer is never sent again: the device is
read first. `web/control.js` holds the steps.

1. Run `insteon-server` on loopback, and `insteon-transport-iroh serve` with a `routes` token.
2. Make a `routes` client and a `control` client for this test alone, and write the config that
   `serve.py` describes, mode 0600.
3. `python3 serve.py CONFIG.json REPORTS.jsonl HOST PORT`, with HOST this computer's address on the
   home network, and open the printed address on the phone.
4. Revoke both clients when done. The page carries their tokens over plain HTTP on the home network.

Tests: `cargo test` and `node --test tests/control.test.mjs`. A pass from a phone needs the page to say
it is outside the home network and the path is `relay`.
