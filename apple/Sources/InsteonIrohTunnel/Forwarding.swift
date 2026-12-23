/// Copies one local connection and one stream into each other until both directions end.
///
/// Each direction's end is passed on by itself, so a client that has finished sending still gets its
/// answer, and so does one whose request the home side stopped reading. An answer that breaks breaks the
/// client's connection. The bytes are never read.
///
/// - Parameter broken: Called when an answer breaks, before the client can notice.
func forward(
  _ local: LocalConnection, _ stream: any HomeStream, watch: LivenessWatch, broken: @escaping @Sendable () async -> Void
) async {
  await watch.streamOpened()
  async let sending: Void = sendAll(from: local, to: stream, watch: watch)
  async let receiving: Void = receiveAll(from: stream, to: local, broken: broken)
  _ = await (sending, receiving)
  await watch.streamClosed()
  local.close()
}

private func sendAll(from local: LocalConnection, to stream: any HomeStream, watch: LivenessWatch) async {
  do {
    while true {
      let chunk = try await local.read()
      do {
        await watch.willSend()
        if !chunk.data.isEmpty { try await stream.write(chunk.data) }
        if chunk.isLast { return try await stream.finish() }
      } catch {
        // The home side stopped reading, and its answer may still be on the way. Closing a connection
        // with bytes unread would throw that answer away, so read the rest until the client ends.
        await stream.reset()
        while try await !local.read().isLast {}
        return
      }
    }
  } catch {
    await stream.reset()
  }
}

private func receiveAll(from stream: any HomeStream, to local: LocalConnection, broken: () async -> Void) async {
  do {
    while case let data = try await stream.read(), !data.isEmpty { try await local.write(data) }
    try await local.finish()
  } catch {
    await broken()
    // Ends the other direction's read as well.
    local.abort()
    await stream.stop()
  }
}
