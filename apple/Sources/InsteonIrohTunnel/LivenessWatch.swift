import Foundation

/// Closes a connection whose home side stopped acknowledging what was sent.
///
/// iroh itself waits up to 30 seconds before it gives a silent connection up. A live home side
/// acknowledges each send at once, whatever the service takes to answer, so silence after a send means
/// that it's gone and a slow answer doesn't. This never reads what the bytes say.
actor LivenessWatch {

  /// How often it looks, and how many looks in a row without an acknowledgment end the connection. A
  /// send is judged 3 to 4 seconds after it.
  private static let interval: Duration = .seconds(1)
  private static let patience = 3

  private let connection: any HomeConnection
  private let clock: any Clock<Duration>
  private var receivedBeforeSend: Int64 = 0
  private var silentLooks = 0
  private var looking: Task<Void, Never>?

  init(connection: any HomeConnection, clock: any Clock<Duration>) {
    self.connection = connection
    self.clock = clock
  }

  /// Call before each send.
  func willSend() {
    let received = connection.receivedDatagrams
    if looking == nil || received > receivedBeforeSend {
      receivedBeforeSend = received
      silentLooks = 0
    }
    if looking == nil { looking = Task { await look() } }
  }

  /// Returns once no send is waiting for an acknowledgment.
  func untilIdle() async {
    await looking?.value
  }

  private func look() async {
    defer { looking = nil }
    while true {
      do { try await clock.sleep(for: Self.interval) } catch { return }
      if connection.isClosed || connection.receivedDatagrams > receivedBeforeSend { return }
      silentLooks += 1
      if silentLooks == Self.patience { return connection.close() }
    }
  }

}
