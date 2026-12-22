//! Carries the Insteon service's loopback HTTP port over iroh.
//!
//! The home side accepts iroh connections with [`ALPN`] and turns each bidirectional QUIC
//! stream into one TCP connection to the service's loopback port, copying bytes both ways
//! and passing half-closes on. It never reads HTTP, so authentication, scopes,
//! idempotent replay and event-stream resume are the service's own, as on the LAN.
//! The client side does the reverse: a local TCP listener whose connections each become
//! one stream to the home endpoint.

pub mod forward;
pub mod keyfile;
pub mod register;
pub mod ticket;

/// The application protocol both sides agree on. One stream carries one HTTP/1.1 connection.
pub const ALPN: &[u8] = b"insteon/http/1";
