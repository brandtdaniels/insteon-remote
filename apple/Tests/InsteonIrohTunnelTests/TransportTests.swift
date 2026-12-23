#if os(macOS)
import CryptoKit
import Foundation
import InsteonClient
import InsteonIrohTunnel
import Testing

/// The Rust transport's binary, from `cargo build --release`. Without it these tests are skipped.
private let transport = ProcessInfo.processInfo.environment["INSTEON_TRANSPORT_IROH"]

/// A service that isn't Insteon's: a fixed answer, a large body, an echo and an answer that takes longer
/// than the tunnel waits for an acknowledgment.
private let standIn = """
  import http.server, socket, sys, time
  BODY = open(sys.argv[1], "rb").read()
  class Handler(http.server.BaseHTTPRequestHandler):
      def answer(self, body):
          self.send_response(200)
          self.send_header("Content-Length", str(len(body)))
          self.end_headers()
          self.wfile.write(body)
      def do_GET(self):
          if self.path == "/slow": time.sleep(12)
          if self.path == "/hold":
              self.send_response(200)
              self.send_header("Content-Type", "text/event-stream")
              self.send_header("Content-Length", "1000")
              self.end_headers()
              self.wfile.write(b": open\\n\\n")
              return time.sleep(60)
          self.answer(BODY if self.path == "/body" else b'{"status":"ok"}')
      def do_POST(self):
          if self.path == "/refuse":
              self.send_response(413)
              self.send_header("Content-Length", "0")
              self.end_headers()
              self.connection.shutdown(socket.SHUT_WR)
              return time.sleep(1)
          self.answer(self.rfile.read(int(self.headers["Content-Length"])))
      def log_message(self, *arguments): pass
  server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
  print(server.server_address[1], flush=True)
  server.serve_forever()
  """

/// A home: the stand-in service and the Rust transport beside it, in a folder of their own.
private final class Home {

  let body: Data
  private let folder: URL
  private let service: Process
  private let port: String
  private var serve: Process?

  init() async throws {
    folder = FileManager.default.temporaryDirectory.appending(path: "insteon-tunnel-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    body = SymmetricKey(size: .init(bitCount: 160_000_000)).withUnsafeBytes { Data($0) }
    try body.write(to: folder.appending(path: "body"))
    let (service, line) = try await Self.launch("/usr/bin/env", ["python3", "-c", standIn, folder.appending(path: "body").path]) { $0 }
    (self.service, port) = (service, line)
  }

  deinit {
    for process in [serve, service].compactMap({ $0 }) {
      kill(process.processIdentifier, SIGKILL)
      process.waitUntilExit()
    }
    try? FileManager.default.removeItem(at: folder)
  }

  /// Starts the transport and gives its ticket. The key stays, so the endpoint id does too.
  func start() async throws -> String {
    let (process, ticket) = try await Self.launch(
      transport!, ["serve", "--key", folder.appending(path: "key").path, "--service", "127.0.0.1:\(port)"]
    ) { $0.hasPrefix("ticket ") ? String($0.dropFirst(7)) : nil }
    serve = process
    return ticket
  }

  func stop(_ signal: Int32) {
    guard let serve else { return }
    kill(serve.processIdentifier, signal)
    serve.waitUntilExit()
    self.serve = nil
  }

  /// Runs a program until it prints the line that `find` wants.
  private static func launch(_ path: String, _ arguments: [String], find: (String) -> String?) async throws -> (Process, String) {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.filter { $0.key != "INSTEON_PLUGIN_TOKEN" }
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    for try await line in output.fileHandleForReading.bytes.lines {
      if let found = find(line) { return (process, found) }
    }
    throw CocoaError(.executableLoad)
  }

  private typealias Pipe = Foundation.Pipe

}

@Suite("Through the Rust transport", .serialized, .enabled(if: transport != nil), .timeLimit(.minutes(1)))
struct TransportTests {

  let session = URLSession(configuration: .ephemeral)

  private func get(_ url: URL) async throws -> Data {
    let (data, response) = try await session.data(from: url)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    return data
  }

  private func post(_ body: Data, to url: URL) async throws -> Data {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    return try await session.upload(for: request, from: body).0
  }

  @Test func requestsAloneAndInParallelAreAnswered() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))
    let ok = Data(#"{"status":"ok"}"#.utf8)

    #expect(try await get(url.appending(path: "health")) == ok)
    let answers = try await withThrowingTaskGroup(of: Data.self) { group in
      for number in 0..<8 { group.addTask { try await post(Data("request \(number)".utf8), to: url) } }
      return try await group.reduce(into: Set<Data>()) { $0.insert($1) }
    }
    #expect(answers == Set((0..<8).map { Data("request \($0)".utf8) }))
    await tunnel.close()
  }

  @Test func twentyMegabytesArriveAsSentBothWays() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))

    #expect(home.body.count == 20_000_000)
    #expect(try await SHA256.hash(data: get(url.appending(path: "body"))) == SHA256.hash(data: home.body))
    #expect(try await SHA256.hash(data: post(home.body, to: url)) == SHA256.hash(data: home.body))
    await tunnel.close()
  }

  @Test func anAnswerSlowerThanTheLivenessLimitArrives() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))
    #expect(try await get(url.appending(path: "slow")) == Data(#"{"status":"ok"}"#.utf8))
    await tunnel.close()
  }

  /// Uses n0's public relay, as a phone away from the home does.
  @Test func aTicketWithOnlyARelayIsAnswered() async throws {
    let home = try await Home()
    let ticket = try await home.start().split(separator: ",").filter { !$0.hasPrefix("i=") }.joined(separator: ",")
    #expect(ticket.contains(",r="))
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: ticket))
    #expect(try await get(url.appending(path: "health")) == Data(#"{"status":"ok"}"#.utf8))
    await tunnel.close()
  }

  /// A home side killed outright says nothing to the tunnel, so only the tunnel's own check notices.
  @Test func aRequestAfterTheHomeSideIsKilledAndRestartedFailsWithinFiveSeconds() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))
    _ = try await post(Data("before".utf8), to: url)

    home.stop(SIGKILL)
    let ticket = try await home.start()
    let elapsed = await ContinuousClock().measure {
      await #expect(throws: (any Error).self) { try await post(Data("after".utf8), to: url) }
    }
    #expect(elapsed < .seconds(5))

    #expect(try await tunnel.openTunnel(to: IrohTicket(parsing: ticket)) == url)
    #expect(try await post(Data("again".utf8), to: url) == Data("again".utf8))
    await tunnel.close()
  }

  /// URLSession sends the read again by itself, so noticing and dialing again have to fit in 5 seconds.
  @Test func aReadAfterTheHomeSideIsKilledFailsWithinFiveSeconds() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))
    _ = try await get(url.appending(path: "health"))
    home.stop(SIGKILL)
    let elapsed = await ContinuousClock().measure {
      await #expect(throws: (any Error).self) { try await get(url.appending(path: "health")) }
    }
    #expect(elapsed < .seconds(5))
    await tunnel.close()
  }

  /// The answer is what matters here, though the request never gets through.
  @Test func anAnswerBeforeTheRequestIsReadArrives() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))
    for _ in 0..<5 {
      var request = URLRequest(url: url.appending(path: "refuse"))
      request.httpMethod = "POST"
      let (_, response) = try await session.upload(for: request, from: home.body)
      #expect((response as? HTTPURLResponse)?.statusCode == 413)
    }
    await tunnel.close()
  }

  @Test func aQuietStreamToAKilledHomeEnds() async throws {
    let home = try await Home()
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: IrohTicket(parsing: home.start()))
    // Returns with the head of an answer whose body never comes, like an event stream with no events.
    let (bytes, _) = try await session.bytes(from: url.appending(path: "hold"))
    home.stop(SIGKILL)
    let elapsed = await ContinuousClock().measure {
      await #expect(throws: (any Error).self) { for try await _ in bytes {} }
    }
    #expect(elapsed < .seconds(10))
    await tunnel.close()
  }

  @Test func aHomeSideThatStaysAwayFailsRequestsAndOpensWithoutHanging() async throws {
    let home = try await Home()
    let ticket = try await IrohTicket(parsing: home.start())
    let tunnel = IrohTunnel()
    let url = try await tunnel.openTunnel(to: ticket)
    _ = try await post(Data("before".utf8), to: url)
    home.stop(SIGTERM)

    let request = await ContinuousClock().measure {
      // A read, which URLSession sends again by itself when its connection breaks.
      await #expect(throws: (any Error).self) { try await get(url.appending(path: "health")) }
    }
    #expect(request < .seconds(5))
    let open = await ContinuousClock().measure {
      await #expect(throws: IrohTunnelError.self) { try await tunnel.openTunnel(to: ticket) }
    }
    #expect(open < .seconds(6))
    await tunnel.close()
  }

}
#endif
