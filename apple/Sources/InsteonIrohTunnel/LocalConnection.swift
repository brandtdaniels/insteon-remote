import Foundation
import Network

/// One TCP connection on this device, with async reads and writes. One task reads and one writes.
struct LocalConnection: Sendable {

  /// Bytes read, and whether the other side has ended its direction.
  struct Chunk: Sendable {
    let data: Data
    let isLast: Bool
  }

  private let connection: NWConnection

  /// Takes a connection that hasn't started, and starts it.
  init(_ connection: NWConnection) {
    self.connection = connection
    // `waiting` means that the connection was refused and would be tried again when the network changes.
    connection.stateUpdateHandler = { [weak connection] state in
      if case .waiting = state { connection?.forceCancel() }
    }
    connection.start(queue: DispatchQueue(label: "InsteonIrohTunnel.connection"))
  }

  func read() async throws -> Chunk {
    try await withCheckedThrowingContinuation { result in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isLast, error in
        if let error {
          result.resume(throwing: error)
        } else {
          result.resume(returning: Chunk(data: data ?? Data(), isLast: isLast))
        }
      }
    }
  }

  func write(_ data: Data) async throws {
    try await send(data, context: .defaultMessage, isLast: false)
  }

  /// Ends this side's direction after what was written. Reads go on.
  func finish() async throws {
    try await send(nil, context: .finalMessage, isLast: true)
  }

  /// Closes the connection after what was written.
  func close() { connection.cancel() }

  /// Breaks the connection off, so that the other side sees an error and not an end.
  func abort() { connection.forceCancel() }

  private func send(_ data: Data?, context: NWConnection.ContentContext, isLast: Bool) async throws {
    try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, any Error>) in
      connection.send(content: data, contentContext: context, isComplete: isLast, completion: .contentProcessed { error in
        if let error { result.resume(throwing: error) } else { result.resume() }
      })
    }
  }

}
