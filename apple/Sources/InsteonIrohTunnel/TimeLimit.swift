/// Runs `work` for at most `limit`, then throws ``IrohTunnelError/timedOut``.
///
/// It doesn't wait for work that lost, because iroh's calls don't notice a cancelled task. A result that
/// comes too late goes to `discard`.
func withTimeLimit<Value: Sendable>(
  _ limit: Duration, clock: any Clock<Duration>, discard: @escaping @Sendable (Value) -> Void,
  _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  let (results, first) = AsyncThrowingStream<Value, any Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
  Task {
    do {
      let value = try await work()
      if case .enqueued = first.yield(value) { first.finish() } else { discard(value) }
    } catch {
      first.finish(throwing: error)
    }
  }
  let timer = Task {
    try await clock.sleep(for: limit)
    first.finish(throwing: IrohTunnelError.timedOut)
  }
  defer { timer.cancel() }
  for try await value in results { return value }
  throw CancellationError()
}
