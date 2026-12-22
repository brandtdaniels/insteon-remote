/// Copies one local connection and one stream into each other until both directions end.
///
/// Each direction's end is passed on by itself, so a client that has finished sending still gets its
/// answer. A direction that breaks breaks the other side's too. The bytes are never read.
func forward(_ local: LocalConnection, _ stream: any HomeStream, watch: LivenessWatch) async {
  async let sent = sendAll(from: local, to: stream, watch: watch)
  async let received = receiveAll(from: stream, to: local)
  if await (sent, received) == (true, true) { local.close() } else { local.abort() }
}

private func sendAll(from local: LocalConnection, to stream: any HomeStream, watch: LivenessWatch) async -> Bool {
  do {
    while true {
      let chunk = try await local.read()
      await watch.willSend()
      if !chunk.data.isEmpty { try await stream.write(chunk.data) }
      if chunk.isLast {
        try await stream.finish()
        return true
      }
    }
  } catch {
    // Says nothing to the client: a home side that stops reading may still be answering.
    await stream.reset()
    return false
  }
}

private func receiveAll(from stream: any HomeStream, to local: LocalConnection) async -> Bool {
  do {
    while case let data = try await stream.read(), !data.isEmpty { try await local.write(data) }
    try await local.finish()
    return true
  } catch {
    // Ends the other direction's read as well.
    local.abort()
    await stream.stop()
    return false
  }
}
