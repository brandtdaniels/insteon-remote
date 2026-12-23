// swift-tools-version: 6.3

import Foundation
import PackageDescription

// The client library comes from a checkout of swift-insteon, beside this repository unless
// SWIFT_INSTEON_PATH names another. The folder has to be called swift-insteon either way, because
// SwiftPM takes a local package's name from it.
let swiftInsteon = ProcessInfo.processInfo.environment["SWIFT_INSTEON_PATH"] ?? "../../swift-insteon"

let package = Package(
  name: "insteon-remote-apple",
  // The lowest IrohLib supports.
  platforms: [.macOS("14.5"), .iOS("17.5")],
  products: [
    .library(name: "InsteonIrohTunnel", targets: ["InsteonIrohTunnel"])
  ],
  dependencies: [
    .package(url: "https://github.com/n0-computer/iroh-ffi", exact: "1.2.0"),
    .package(path: swiftInsteon)
  ],
  targets: [
    .target(
      name: "InsteonIrohTunnel",
      dependencies: [
        .product(name: "IrohLib", package: "iroh-ffi"),
        .product(name: "InsteonClient", package: "swift-insteon")
      ]
    ),
    .testTarget(
      name: "InsteonIrohTunnelTests",
      dependencies: ["InsteonIrohTunnel", .product(name: "InsteonClient", package: "swift-insteon")]
    )
  ],
  swiftLanguageModes: [.v6]
)
