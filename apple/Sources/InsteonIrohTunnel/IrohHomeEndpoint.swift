import Foundation
import IrohLib

/// The protocol both ends agree on: one stream carries one HTTP connection.
private let alpn = Data("insteon/http/1".utf8)

/// An endpoint of iroh's own library, with n0's public relays and address lookup.
struct IrohHomeEndpoint: HomeEndpoint {

  private let endpoint: Endpoint

  static func bind() async throws -> any HomeEndpoint {
    let builder = EndpointBuilder()
    builder.applyN0()
    // The same spelling as a ticket's relay gets. With both spellings, this device would connect to one
    // relay twice under one id, and a relay keeps only the later of two such connections.
    let relays = RelayMode.defaultMode().relayMap().urls().map(withoutTrailingDot)
    builder.relayMode(mode: try RelayMode.customFromUrls(urls: relays))
    return IrohHomeEndpoint(endpoint: try await builder.bind())
  }

  func connect(to address: HomeAddress) async throws -> any HomeConnection {
    let id = try EndpointId.fromBytes(bytes: address.id)
    let target = EndpointAddr(id: id, relayUrl: address.relay, addresses: address.direct)
    return IrohHomeConnection(connection: try await endpoint.connect(addr: target, alpn: alpn))
  }

  func close() async {
    try? await endpoint.close()
  }

}

struct IrohHomeConnection: HomeConnection {

  let connection: Connection

  var isClosed: Bool { connection.closeReason() != nil }
  var receivedDatagrams: Int64 { connection.stats().udpRxDatagrams }

  func openStream() async throws -> any HomeStream {
    let stream = try await connection.openBi()
    return IrohHomeStream(sending: stream.send(), receiving: stream.recv())
  }

  func close() {
    try? connection.close(errorCode: 0, reason: Data())
  }

}

private struct IrohHomeStream: HomeStream {

  let sending: SendStream
  let receiving: RecvStream

  func read() async throws -> Data { try await receiving.read(sizeLimit: 65536) }
  func write(_ data: Data) async throws { try await sending.writeAll(buf: data) }
  func finish() async throws { try await sending.finish() }
  func reset() async { try? await sending.reset(errorCode: 1) }
  func stop() async { try? await receiving.stop(errorCode: 1) }

}
