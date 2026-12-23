import Foundation

/// Closes a connection whose home side went silent while a stream is open.
///
/// iroh itself waits up to 30 seconds before it gives a silent connection up. A live home side
/// acknowledges each send at once, whatever the service takes to answer, and iroh's heartbeat brings a
/// datagram every 5 seconds even when no stream sends. So a slow answer or a quiet event stream is never
/// taken for a home that's gone. This never reads what the bytes say and sends nothing of its own.
actor LivenessWatch {

  private static let interval: Duration = .seconds(1)

  /// How many looks in a row may see nothing after a send: it's judged 3 to 4 seconds after it.
  private static let patienceAfterSend = 4

  /// The same with nothing sent: more than a heartbeat, so a home that goes while a stream is quiet is
  /// noticed within 9 seconds.
  private static let patienceWhenQuiet = 8

  private let connection: any HomeConnection
  private let clock: any Clock<Duration>
  private var streams = 0
  private var received: Int64 = 0
  private var awaitsAcknowledgment = false
  private var silentLooks = 0
  private var looking: Task<Void, Never>?

  init(connection: any HomeConnection, clock: any Clock<Duration>) {
    self.connection = connection
    self.clock = clock
  }

  func streamOpened() {
    streams += 1
    guard looking == nil else { return }
    received = connection.receivedDatagrams
    awaitsAcknowledgment = false
    silentLooks = 0
    looking = Task { await look() }
  }

  func streamClosed() {
    streams -= 1
    guard streams == 0 else { return }
    looking?.cancel()
    looking = nil
  }

  /// Call before each send.
  func willSend() {
    _ = hasHeard()
    guard !awaitsAcknowledgment else { return }
    awaitsAcknowledgment = true
    silentLooks = 0
  }

  private func look() async {
    while true {
      try? await clock.sleep(for: Self.interval)
      if Task.isCancelled || connection.isClosed { return }
      if hasHeard() { continue }
      silentLooks += 1
      if silentLooks >= (awaitsAcknowledgment ? Self.patienceAfterSend : Self.patienceWhenQuiet) { return connection.close() }
    }
  }

  /// Whether a datagram came since the last time this was asked.
  private func hasHeard() -> Bool {
    let now = connection.receivedDatagrams
    guard now > received else { return false }
    received = now
    awaitsAcknowledgment = false
    silentLooks = 0
    return true
  }

}
