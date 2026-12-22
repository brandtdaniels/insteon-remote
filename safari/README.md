# Safari test page

A throwaway page that dials a ticket from a browser, for testing from a phone on cellular without
installing an app. A browser can't send UDP, so every path is a relay. See `safari/RESULTS.md`.
Build with `scripts/build-safari.sh`, which needs `wasm-bindgen` 0.2.130 and Node. On a Mac, first run
`rustup component add llvm-tools` and set `AR_wasm32_unknown_unknown` to Rust's `llvm-ar`.
Serve `web/` plus a small file named `ping`, with
`@TICKET@` in `index.html` replaced by a ticket. `safari/src/ticket.rs` is a copy of `src/ticket.rs`.

`Cargo.lock` pins iroh 1.7.0, wasm-bindgen 0.2.130 and getrandom 0.2.17.
