import Foundation
import InsteonClient

/// Reaches home endpoints over iroh and gives each one a port on this device.
///
/// Give it to `IrohRouteOpener`. One iroh endpoint serves every ticket, with one connection per home
/// endpoint. A port listens on 127.0.0.1 only, and each connection to it becomes one stream that
/// forwards bytes both ways without reading HTTP.
///
/// A request to a home that went away normally fails within 5 seconds, or 9 when the home disappears at
/// the moment the request is sent: packets the relay still delivers look like a live home. One that the
/// home had already taken, or an event stream, ends within 9 seconds of the home going silent. The tunnel
/// sends nothing twice: the outcome of such a request is unknown, so read the state before deciding.
/// Connections to the port are then refused for 2 seconds, and the next one dials again.
public actor IrohTunnel: IrohTunneling {

  private static let openLimit: Duration = .seconds(5)

  /// How long iroh may take to start. It only opens sockets on this device.
  private static let startLimit: Duration = .seconds(3)

  private let clock: any Clock<Duration>
  private let bind: @Sendable () async throws -> any HomeEndpoint
  private var endpoint: (any HomeEndpoint)?
  private var starting: Task<any HomeEndpoint, any Error>?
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

  /// Closes every port and connection, within 5 seconds. The tunnel can't be used again.
  public func close() async {
    isClosed = true
    let open = links.values
    links = [:]
    for link in open { await link.close() }
    // One that is still starting is closed when it has started.
    guard let endpoint else { return }
    self.endpoint = nil
    try? await withTimeLimit(Self.openLimit, clock: clock, discard: { _ in }) { await endpoint.close() }
  }

  private func sharedEndpoint() async throws -> any HomeEndpoint {
    if isClosed { throw IrohTunnelError.closed }
    if let endpoint { return endpoint }
    if let starting { return try await starting.value }
    let start = Task { [bind, clock] in
      try await withTimeLimit(Self.startLimit, clock: clock, discard: { late in Task { await late.close() } }) { try await bind() }
    }
    starting = start
    defer { starting = nil }
    let started = try await start.value
    if isClosed {
      Task { await started.close() }
      throw IrohTunnelError.closed
    }
    endpoint = started
    return started
  }

}
