# iPhone Safari over cellular to the Mac mini, through iroh's relay (2026-12-22)

iroh 1.7.0 built for wasm32, stand-in server on the mini (no Insteon server, token or Hub).

| Client | Network | First request | Median of 20 | Slowest | Answered | Path |
| --- | --- | --- | --- | --- | --- | --- |
| Chromium on the mini | home | 433 ms | 84 ms | 89 ms | 20/20 | relay |
| WebKit on the mini | home | 565 ms | 85 ms | 90 ms | 20/20 | relay |
| an iPhone, Safari | outside home | 1187 ms | 116 ms | 132 ms | 20/20 | relay |

One run each. "Outside home" means the phone could no longer reach the page's server on the home network.
First request includes starting the endpoint and connecting.

- WebKit refuses hosts that end in a dot, and n0's relay URLs do (`https://usw1-1.relay.n0.iroh.link./`).
  The WebSocket closes with 1006. `undotted` in src/lib.rs removes the dot.
- Building ring for wasm32 on a Mac needs Rust's `llvm-ar`: Apple's `ar` can't index wasm objects.

Not shown: a direct (hole-punched) path, which a browser can't make; a Wi-Fi to cellular change
during a connection; a native iOS client.
