# Safari test page

A throwaway page that dials a ticket from a browser, for testing from a phone on cellular without
installing an app. A browser can't send UDP, so every path is a relay. See `safari/RESULTS.md`.
Build on a Mac: `rustup target add wasm32-unknown-unknown`, `rustup component add llvm-tools`, set
`CC_wasm32_unknown_unknown` to clang and `AR_wasm32_unknown_unknown` to Rust's `llvm-ar`, then
`cargo build --release --target wasm32-unknown-unknown` and `wasm-bindgen` 0.2.130 with
`--target web --no-typescript --out-dir web`. Serve `web/` plus a small file named `ping`, with
`@TICKET@` in `index.html` replaced by a ticket. `safari/src/ticket.rs` is a copy of `src/ticket.rs`.

`Cargo.lock` is not committed yet: copy the transport's `Cargo.lock` beside this `Cargo.toml` and let
cargo update it, then check that iroh stays 1.7.0, wasm-bindgen 0.2.130 and getrandom 0.2.17.
