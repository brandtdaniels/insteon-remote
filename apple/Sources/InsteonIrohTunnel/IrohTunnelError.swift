import Foundation

/// Why a tunnel didn't open. It names no address, ticket or relay, so it's safe in a log.
public enum IrohTunnelError: Error, Equatable, Sendable {

  /// The ticket's endpoint id isn't a key.
  case invalidEndpoint

  /// The home endpoint didn't answer in time.
  case timedOut

  /// iroh couldn't start, or couldn't reach the home endpoint.
  case unreachable

  /// This device refused a loopback port.
  case cannotListen

  /// The tunnel was closed.
  case closed

}

extension IrohTunnelError: LocalizedError {

  public var errorDescription: String? {
    switch self {
    case .invalidEndpoint: "The ticket's endpoint id isn't one."
    case .timedOut: "The home endpoint didn't answer in time."
    case .unreachable: "The home endpoint couldn't be reached."
    case .cannotListen: "This device couldn't open a local port for the tunnel."
    case .closed: "The tunnel is closed."
    }
  }

}
