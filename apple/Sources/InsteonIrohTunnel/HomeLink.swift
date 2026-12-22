import Foundation

/// The connection to one home endpoint and the loopback port that leads to it.
actor HomeLink {

  /// How long a client's connection waits for the home endpoint to be dialed again, so that with the
  /// time to notice and to fail, a request never hangs past 5 seconds.
  private static let redialLimit: Duration = .seconds(4)

  /// How long after a failed redial clients' connections are refused at once. URLSession sends a read
  /// that broke twice more, and a client may ask again too: each would wait for a dial of its own, and
  /// together they would hang far past 5 seconds.
  private static let rest: Duration = .seconds(2)

  private struct Live {
    let connection: any HomeConnection
    let watch: LivenessWatch
  }

  private let endpoint: @Sendable () async throws -> any HomeEndpoint
  private let clock: any Clock<Duration>
  private var address: HomeAddress
  private var live: Live?
  private var dialing: Task<Live, any Error>?
  private var listening: Task<LoopbackListener, any Error>?
  /// Whether the rest after a failed redial is over.
  private var isRested: @Sendable () -> Bool = { true }
  private var isClosed = false

  init(address: HomeAddress, clock: any Clock<Duration>, endpoint: @escaping @Sendable () async throws -> any HomeEndpoint) {
    self.address = address
    self.clock = clock
    self.endpoint = endpoint
  }

  /// Makes sure that the home endpoint answers, and gives the port that leads to it.
  func open(_ address: HomeAddress, limit: Duration) async throws -> URL {
    self.address = address
    _ = try await connection(limit: limit)
    return try await listener().url
  }

  func close() async {
    isClosed = true
    dialing?.cancel()
    live?.connection.close()
    live = nil
    try? await listening?.value.stop()
    listening = nil
  }

  /// The connection, dialed again if it has closed. Callers at the same time share one dial.
  private func connection(limit: Duration) async throws -> Live {
    if isClosed { throw IrohTunnelError.closed }
    if let live, !live.connection.isClosed { return live }
    if let dialing { return try await dialing.value }
    let dial = Task { [address, clock, endpoint] in
      do {
        let connection = try await withTimeLimit(limit, clock: clock, discard: { $0.close() }) {
          try await endpoint().connect(to: address)
        }
        return Live(connection: connection, watch: LivenessWatch(connection: connection, clock: clock))
      } catch let error as IrohTunnelError {
        throw error
      } catch {
        // iroh's own error can hold addresses.
        throw IrohTunnelError.unreachable
      }
    }
    dialing = dial
    defer { dialing = nil }
    let made = try await dial.value
    if isClosed {
      made.connection.close()
      throw IrohTunnelError.closed
    }
    live = made
    return made
  }

  /// The connection for a client of the port, or an error at once if a redial has just failed.
  private func connectionForClient() async throws -> Live {
    guard isRested() || live?.connection.isClosed == false else { throw IrohTunnelError.unreachable }
    do {
      return try await connection(limit: Self.redialLimit)
    } catch {
      isRested = clock.passed(Self.rest)
      throw error
    }
  }

  private func listener() async throws -> LoopbackListener {
    if isClosed { throw IrohTunnelError.closed }
    if let listening { return try await listening.value }
    let accept: @Sendable (LocalConnection) -> Void = { [weak self] local in
      guard let self else { return local.abort() }
      Task { await self.serve(local) }
    }
    let lost: @Sendable () -> Void = { [weak self] in
      guard let self else { return }
      Task { await self.lostListener() }
    }
    let start = Task { try await LoopbackListener.start(accept: accept, lost: lost) }
    listening = start
    do {
      return try await start.value
    } catch {
      listening = nil
      throw error
    }
  }

  /// The next open listens again. The port may differ then.
  private func lostListener() async {
    let lost = listening
    listening = nil
    try? await lost?.value.stop()
  }

  /// Carries one client connection. Nothing was sent before the stream opens, so dialing again here
  /// resends nothing.
  private nonisolated func serve(_ local: LocalConnection) async {
    guard let live = try? await connectionForClient(), let stream = try? await live.connection.openStream() else {
      return local.abort()
    }
    await forward(local, stream, watch: live.watch)
  }

}

extension Clock where Duration == Swift.Duration {

  /// Whether `duration` has passed since this call.
  fileprivate func passed(_ duration: Duration) -> @Sendable () -> Bool {
    let end = now.advanced(by: duration)
    return { now >= end }
  }

}
