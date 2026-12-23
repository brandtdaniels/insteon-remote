import Foundation

/// This device's iroh endpoint, which dials home endpoints. A test gives the tunnel one of its own.
protocol HomeEndpoint: Sendable {
  func connect(to address: HomeAddress) async throws -> any HomeConnection
  func close() async
}

/// A connection to one home endpoint.
protocol HomeConnection: Sendable {
  var isClosed: Bool { get }
  /// How many datagrams came from the home side so far. Every send is acknowledged by one.
  var receivedDatagrams: Int64 { get }
  func openStream() async throws -> any HomeStream
  /// Closes the connection, which fails every read and write on its streams.
  func close()
}

/// A stream with two directions that end apart. One task reads and one writes: `stop` waits for a read
/// in progress, and `reset` for a write.
protocol HomeStream: Sendable {
  /// The next bytes, or none at the end.
  func read() async throws -> Data
  func write(_ data: Data) async throws
  /// Ends the sending direction after what was written.
  func finish() async throws
  /// Breaks the sending direction off.
  func reset() async
  /// Refuses the rest of the receiving direction.
  func stop() async
}
