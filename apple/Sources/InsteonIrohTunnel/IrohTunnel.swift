import Foundation
import InsteonClient

/// Reaches home endpoints over iroh and gives each one a port on this device.
///
/// Give it to `IrohRouteOpener`. One iroh endpoint serves every ticket, with one connection per home
/// endpoint. A port listens on 127.0.0.1 only, and each connection to it becomes one stream that
/// forwards bytes both ways without reading HTTP.
///
/// A home that goes away fails the requests in progress within 5 seconds, and nothing is sent twice:
/// the outcome of such a request is unknown, so read the state before deciding. The next connection to
/// the port dials again.
public actor IrohTunnel: IrohTunneling {

  private static let openLimit: Duration = .seconds(5)

  private let clock: any Clock<Duration>
  private let bind: @Sendable () async throws -> any HomeEndpoint
  private var endpoint: Task<any HomeEndpoint, any Error>?
  private var links: [Data: HomeLink] = [:]
  private var isClosed = false

  public init() {
    self.init(clock: ContinuousClock(), bind: IrohHomeEndpoint.bind)
  }

  init(clock: any Clock<Duration>, bind: @escaping @Sendable () async throws -> any HomeEndpoint) {
    self.clock = clock
    self.bind = bind
  }

  /// Dials the ticket's endpoint, or reuses its connection, and says which local address leads there.
  ///
  /// A ticket for an endpoint that is already open gives the same address, and its relay and direct
  /// addresses are the ones the next dial uses.
  ///
  /// - Throws: ``IrohTunnelError``, within 5 seconds if the endpoint doesn't answer.
  public func openTunnel(to ticket: IrohTicket) async throws -> URL {
    if isClosed { throw IrohTunnelError.closed }
    let address = try HomeAddress(ticket)
    let link = links[address.id] ?? HomeLink(address: address, clock: clock) { [weak self] in
      guard let self else { throw IrohTunnelError.closed }
      return try await self.sharedEndpoint()
    }
    links[address.id] = link
    return try await link.open(address, limit: Self.openLimit)
  }

  /// Closes every port and connection. The tunnel can't be used again.
  public func close() async {
    isClosed = true
    let open = links.values
    links = [:]
    for link in open { await link.close() }
    if let endpoint = try? await endpoint?.value { await endpoint.close() }
    endpoint = nil
  }

  private func sharedEndpoint() async throws -> any HomeEndpoint {
    if isClosed { throw IrohTunnelError.closed }
    if let endpoint { return try await endpoint.value }
    let start = Task { [bind] in try await bind() }
    endpoint = start
    do {
      return try await start.value
    } catch {
      endpoint = nil
      throw error
    }
  }

}
