import Foundation

@testable import InsteonIrohTunnel

/// A clock that moves only when a test moves it.
final class ManualClock: Clock, @unchecked Sendable {

  struct Instant: InstantProtocol {
    var offset: Duration
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
  }

  private struct Sleeper {
    let deadline: Instant
    let wake: CheckedContinuation<Void, any Error>
  }

  private let lock = NSLock()
  private var time = Instant(offset: .zero)
  private var sleepers: [UUID: Sleeper] = [:]
  private var arrivals: [(count: Int, wake: CheckedContinuation<Void, Never>)] = []

  var now: Instant { lock.withLock { time } }
  let minimumResolution: Duration = .zero

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
          if Task.isCancelled || deadline <= time {
            if Task.isCancelled { wake.resume(throwing: CancellationError()) } else { wake.resume() }
            return []
          }
          sleepers[id] = Sleeper(deadline: deadline, wake: wake)
          let met = arrivals.filter { $0.count <= sleepers.count }
          arrivals.removeAll { $0.count <= sleepers.count }
          return met.map(\.wake)
        }
        ready.forEach { $0.resume() }
      }
    } onCancel: {
      lock.withLock { sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
    }
  }

  /// Returns once `count` tasks sleep on this clock.
  func sleeping(_ count: Int = 1) async {
    await withCheckedContinuation { wake in
      let met = lock.withLock { () -> Bool in
        if sleepers.count >= count { return true }
        arrivals.append((count, wake))
        return false
      }
      if met { wake.resume() }
    }
  }

  /// Whether no task sleeps on this clock.
  var isIdle: Bool { lock.withLock { sleepers.isEmpty } }

  func advance(by duration: Duration) {
    let due = lock.withLock { () -> [Sleeper] in
      time = time.advanced(by: duration)
      let due = sleepers.filter { $0.value.deadline <= time }
      due.keys.forEach { sleepers.removeValue(forKey: $0) }
      return Array(due.values)
    }
    due.forEach { $0.wake.resume() }
  }

}

struct Broken: Error, CustomStringConvertible {
  /// What a library might put in an error, which must never reach a caller.
  let description = "failed at 192.0.2.20:49694 through https://relay.example/"
}

/// Bytes in order, with an end or a break, that a reader waits on.
actor Pipe {

  private var chunks: [Data] = []
  private var ended = false
  private var broken = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func write(_ data: Data) { chunks.append(data); wake() }
  func end() { ended = true; wake() }
  func fail() { broken = true; wake() }

  /// Empty at the end.
  func read() async throws -> Data {
    while true {
      if broken { throw Broken() }
      if !chunks.isEmpty { return chunks.removeFirst() }
      if ended { return Data() }
      await withCheckedContinuation { waiting.append($0) }
    }
  }

  func readToEnd() async throws -> Data {
    var all = Data()
    while case let chunk = try await read(), !chunk.isEmpty { all.append(chunk) }
    return all
  }

  private func wake() {
    let ready = waiting
    waiting = []
    ready.forEach { $0.resume() }
  }

}

/// Closed until a test opens it.
actor Gate {
  private(set) var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  func open() {
    isOpen = true
    waiting.forEach { $0.resume() }
    waiting = []
  }
  func pass() async {
    if !isOpen { await withCheckedContinuation { waiting.append($0) } }
  }
}

/// One stream: `sent` is what the tunnel wrote, `answer` what the home side says back.
final class FakeStream: HomeStream {
  let sent = Pipe()
  let answer = Pipe()
  func read() async throws -> Data { try await answer.read() }
  func write(_ data: Data) async throws {
    if await refused.isOpen { throw Broken() }
    await sent.write(data)
  }
  /// Makes the next writes fail, as when the home side stops reading.
  func refuse() async { await refused.open() }
  private let refused = Gate()
  func finish() async throws { await sent.end() }
  func reset() async { await sent.fail() }
  func stop() async { await answer.fail() }
}

final class FakeConnection: HomeConnection, @unchecked Sendable {

  private let lock = NSLock()
  private var closed = false
  private var received: Int64 = 0
  private var streams: [FakeStream] = []
  private let opened: AsyncStream<FakeStream>.Continuation
  let streamsOpened: AsyncStream<FakeStream>
  let closes: AsyncStream<Void>
  private let closing: AsyncStream<Void>.Continuation

  init(hasNoStreams: Bool = false) {
    self.hasNoStreams = hasNoStreams
    (streamsOpened, opened) = AsyncStream.makeStream()
    (closes, closing) = AsyncStream.makeStream()
  }

  var isClosed: Bool { lock.withLock { closed } }
  var receivedDatagrams: Int64 { lock.withLock { received } }
  func receiveDatagram() { lock.withLock { received += 1 } }

  /// Makes opening a stream wait forever, as when the home side allows no more.
  let hasNoStreams: Bool

  func openStream() async throws -> any HomeStream {
    if isClosed { throw Broken() }
    if hasNoStreams { await Gate().pass() }
    let stream = FakeStream()
    lock.withLock { streams.append(stream) }
    opened.yield(stream)
    return stream
  }

  func close() {
    let open = lock.withLock { () -> [FakeStream] in closed = true; return streams }
    closing.yield()
    Task { for stream in open { await stream.answer.fail(); await stream.sent.fail() } }
  }

  func nextStream() async -> FakeStream {
    var iterator = streamsOpened.makeAsyncIterator()
    return await iterator.next()!
  }

  func untilClosed() async {
    var iterator = closes.makeAsyncIterator()
    _ = await iterator.next()
  }

}

/// Dials whatever a test says each dial does.
actor FakeEndpoint: HomeEndpoint {

  enum Dial { case connect(FakeConnection), fail, hang, failAfter(Gate) }

  private var plan: [Dial]
  private(set) var dialed: [HomeAddress] = []
  private(set) var isClosed = false

  init(_ plan: [Dial], hangsOnClose: Bool = false) {
    self.plan = plan
    self.hangsOnClose = hangsOnClose
  }

  private let hangsOnClose: Bool
  private let closing = Gate()
  func untilClosed() async { await closing.pass() }
  private var dialsWanted: [(count: Int, wake: CheckedContinuation<Void, Never>)] = []

  /// Returns once `count` dials have started.
  func dialing(_ count: Int) async {
    if dialed.count < count { await withCheckedContinuation { dialsWanted.append((count, $0)) } }
  }

  func connect(to address: HomeAddress) async throws -> any HomeConnection {
    dialed.append(address)
    dialsWanted.filter { $0.count <= dialed.count }.forEach { $0.wake.resume() }
    dialsWanted.removeAll { $0.count <= dialed.count }
    switch plan.isEmpty ? .fail : plan.removeFirst() {
    case .connect(let connection): return connection
    case .fail: throw Broken()
    case .failAfter(let gate):
      await gate.pass()
      throw Broken()
    case .hang:
      // iroh's calls don't notice a cancelled task, so this one doesn't either.
      await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
      throw Broken()
    }
  }

  func close() async {
    isClosed = true
    await closing.open()
    if hangsOnClose { await Gate().pass() }
  }

}
