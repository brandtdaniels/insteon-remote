import Foundation
import InsteonClient

/// Where to dial a home endpoint, in the form iroh's Swift library takes.
struct HomeAddress: Equatable, Sendable {

  /// The endpoint's public key, 32 bytes.
  let id: Data

  /// The ticket's first relay. The library's address holds one.
  let relay: String?

  /// Direct addresses, as `host:port`.
  let direct: [String]

  init(_ ticket: IrohTicket) throws(IrohTunnelError) {
    guard let id = decodeZBase32(ticket.endpointID) else { throw .invalidEndpoint }
    self.id = id
    relay = ticket.relays.first.map { withoutTrailingDot($0.absoluteString) }
    direct = ticket.directAddresses
  }

}

/// The URL with no dot at the end of its host. `relay.example.` and `relay.example` are one host, but
/// WebKit's stack refuses the first.
func withoutTrailingDot(_ url: String) -> String {
  guard var parts = URLComponents(string: url), let host = parts.host, host.hasSuffix("."), host.count > 1 else { return url }
  parts.host = String(host.dropLast())
  return parts.string ?? url
}

/// The relay as `known` spells it, whether or not its host ends in a dot there.
///
/// iroh takes two spellings for two relays and would connect to one relay twice under one id, of which
/// the relay keeps only the later. Its own list and what a home publishes for lookup have the dot.
func spelled(_ relay: String, as known: [String]) -> String {
  known.first { withoutTrailingDot($0) == withoutTrailingDot(relay) } ?? relay
}

/// 52 characters hold 32 bytes and 4 bits that have to be zero.
private func decodeZBase32(_ text: String) -> Data? {
  let alphabet = Array("ybndrfg8ejkmcpqxot1uwisza345h769")
  guard text.count == 52 else { return nil }
  var out = Data()
  var buffer = 0
  var bits = 0
  for character in text {
    guard let value = alphabet.firstIndex(of: character) else { return nil }
    buffer = (buffer << 5 | value) & 0xFFF
    bits += 5
    if bits >= 8 {
      bits -= 8
      out.append(UInt8(buffer >> bits & 0xFF))
    }
  }
  return buffer & 0xF == 0 ? out : nil
}
