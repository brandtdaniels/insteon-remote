import Foundation
import Network

/// Listens on a port of 127.0.0.1 that the system picks, so no other device can connect.
final class LoopbackListener: Sendable {

  /// The address that reaches the listener on this device.
  let url: URL

  private let listener: NWListener

  private init(listener: NWListener, url: URL) {
    self.listener = listener
    self.url = url
  }

  /// - Parameters:
  ///   - accept: Takes each connection.
  ///   - lost: Called when the port stops working, such as after the system suspended the app.
  static func start(
    accept: @escaping @Sendable (LocalConnection) -> Void, lost: @escaping @Sendable () -> Void
  ) async throws(IrohTunnelError) -> LoopbackListener {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    guard let listener = try? NWListener(using: parameters) else { throw .cannotListen }
    listener.newConnectionHandler = { accept(LocalConnection($0)) }

    let (states, state) = AsyncStream<Bool>.makeStream()
    listener.stateUpdateHandler = { new in
      switch new {
      case .ready: state.yield(true)
      case .failed, .waiting:
        state.yield(false)
        lost()
      case .cancelled: state.finish()
      default: break
      }
    }
    listener.start(queue: DispatchQueue(label: "InsteonIrohTunnel.listener"))
    var iterator = states.makeAsyncIterator()
    guard await iterator.next() == true, let port = listener.port?.rawValue, let url = URL(string: "http://127.0.0.1:\(port)") else {
      listener.cancel()
      throw .cannotListen
    }
    return LoopbackListener(listener: listener, url: url)
  }

  func stop() { listener.cancel() }

}
