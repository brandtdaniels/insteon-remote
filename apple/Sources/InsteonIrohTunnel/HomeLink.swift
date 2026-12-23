import Foundation

/// The connection to one home endpoint and the loopback port that leads to it.
actor HomeLink {

  /// How long a client's connection waits for the home endpoint to be dialed again, so that with the
  /// time to notice and to fail, a request normally fails within 5 seconds. ``IrohTunnel`` says when not.
  private static let redialLimit: Duration = .seconds(4)

  /// How long clients' connections are refused at once after the home side was lost with a request in
  /// progress, or couldn't be dialed again. URLSession sends a read that broke twice more, and a client
  /// may ask again too: each would wait for a dial of its own, and together they would hang far past 5
  /// seconds.
  private static let rest: Duration = .seconds(2)

  /// How long a stream may take to open. It opens at once unless the home side allows no more.
  private static let streamLimit: Duration = .milliseconds(500)

  private struct Live {
    let connection: any HomeConnection
    let watch: LivenessWatch
  }

  private struct Dialing {
    let address: HomeAddress
    let task: Task<Live, any Error>
  }

  private let endpoint: @Sendable () async throws -> any HomeEndpoint
  private let clock: any Clock<Duration>
  private(set) var address: HomeAddress
  private var live: Live?
  private var dialing: Dialing?
  private var listening: Task<LoopbackListener, any Error>?
  /// Whether the rest after a loss is over.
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
    live?.connection.close()
    live = nil
    try? await listening?.value.stop()
    listening = nil
  }

  /// The connection, dialed again if it has closed. Callers at the same time share one dial.
  private func connection(limit: Duration) async throws -> Live {
    if isClosed { throw IrohTunnelError.closed }
    if let live, !live.connection.isClosed { return live }
    guard let dialing, dialing.address != address else { return try await dial(limit: limit) }
    // The dial under way uses an older ticket's addresses. If they fail, the new ones may not.
    let left = clock.countdown(from: limit)
    do {
      return try await dialing.task.value
    } catch {
      guard left() > .zero else { throw error }
      return try await dial(limit: left())
    }
  }

  /// Dials the address, or joins the dial to it that is under way.
  private func dial(limit: Duration) async throws -> Live {
    if let dialing, dialing.address == address { return try await dialing.task.value }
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
    dialing = Dialing(address: address, task: dial)
    defer { if dialing?.task == dial { dialing = nil } }
    let made = try await dial.value
    if isClosed {
      made.connection.close()
      throw IrohTunnelError.closed
    }
    live = made
    return made
  }

  /// The connection for a client of the port, or an error at once if the home side was just lost.
  private func connectionForClient() async throws -> Live {
    guard isRested() || live?.connection.isClosed == false else { throw IrohTunnelError.unreachable }
    do {
      return try await connection(limit: Self.redialLimit)
    } catch {
      isRested = clock.passed(Self.rest)
      throw error
    }
  }

  /// Starts the rest if an answer broke because the connection was lost, and not its stream alone.
  private func lostAnswer(on connection: any HomeConnection) {
    if connection.isClosed { isRested = clock.passed(Self.rest) }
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
    guard let live = try? await connectionForClient(), let stream = try? await openStream(on: live.connection) else {
      return local.abort()
    }
    await forward(local, stream, watch: live.watch) { [weak self] in await self?.lostAnswer(on: live.connection) }
  }

  private nonisolated func openStream(on connection: any HomeConnection) async throws -> any HomeStream {
    try await withTimeLimit(Self.streamLimit, clock: clock, discard: { late in Task { await late.reset(); await late.stop() } }) {
      try await connection.openStream()
    }
  }

}

extension Clock where Duration == Swift.Duration {

  /// How much of `limit` is left, counted from this call.
  fileprivate func countdown(from limit: Duration) -> @Sendable () -> Duration {
    let start = now
    return { limit - start.duration(to: now) }
  }

  /// Whether `duration` has passed since this call.
  fileprivate func passed(_ duration: Duration) -> @Sendable () -> Bool {
    let end = now.advanced(by: duration)
    return { now >= end }
  }

}
