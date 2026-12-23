import Foundation
import InsteonClient
import Network
import Testing

@testable import InsteonIrohTunnel

private let one = "io9eqhr6dcprmdk339oi88xw6s5somikztzfkztxr8zygse8p43o"
private let two = String(repeating: "y", count: 52)

private func ticket(_ id: String = one, port: Int = 49694) throws -> IrohTicket {
  try IrohTicket(parsing: "iroh1:\(id),r=https://relay.example/,i=192.0.2.20:\(port)")
}

/// A TCP client of the tunnel's port.
private func connect(_ url: URL, host: String? = nil) -> LocalConnection {
  LocalConnection(NWConnection(host: .init(host ?? url.host()!), port: .init(rawValue: UInt16(url.port!))!, using: .tcp))
}

private func readToEnd(_ connection: LocalConnection) async throws -> Data {
  var all = Data()
  while true {
    let chunk = try await connection.read()
    all.append(chunk.data)
    if chunk.isLast { return all }
  }
}

@Suite("The tunnel", .timeLimit(.minutes(1)))
struct IrohTunnelTests {

  let clock = ManualClock()

  private func tunnel(_ endpoint: FakeEndpoint) -> IrohTunnel {
    IrohTunnel(clock: clock) { endpoint }
  }

  // MARK: Opening

  @Test func itListensOnALoopbackPort() async throws {
    let tunnel = tunnel(FakeEndpoint([.connect(FakeConnection())]))
    let url = try await tunnel.openTunnel(to: ticket())

    #expect(url.scheme == "http" && url.host() == "127.0.0.1")
    #expect((1...65535).contains(url.port ?? 0))
    await tunnel.close()
  }

  @Test func itRefusesConnectionsToTheDevicesOtherAddresses() async throws {
    let tunnel = tunnel(FakeEndpoint([.connect(FakeConnection())]))
    let url = try await tunnel.openTunnel(to: ticket())
    for address in otherAddresses() {
      await #expect(throws: (any Error).self) { try await connect(url, host: address).write(Data("x".utf8)) }
    }
    await tunnel.close()
  }

  @Test func aTicketOpenedAgainReturnsTheSameAddressAndDialsOnce() async throws {
    let endpoint = FakeEndpoint([.connect(FakeConnection())])
    let tunnel = tunnel(endpoint)

    let first = try await tunnel.openTunnel(to: ticket())
    let again = try await tunnel.openTunnel(to: ticket(port: 50000))

    #expect(first == again)
    #expect(await endpoint.dialed.count == 1)
    await tunnel.close()
  }

  @Test func opensAtTheSameTimeShareOneDialAndOneAddress() async throws {
    let endpoint = FakeEndpoint([.connect(FakeConnection())])
    let tunnel = tunnel(endpoint)
    let urls = try await withThrowingTaskGroup(of: URL.self) { group in
      for _ in 0..<8 { group.addTask { try await tunnel.openTunnel(to: ticket()) } }
      return try await group.reduce(into: Set<URL>()) { $0.insert($1) }
    }
    #expect(urls.count == 1)
    #expect(await endpoint.dialed.count == 1)
    await tunnel.close()
  }

  @Test func twoEndpointsGetTheirOwnAddressesFromOneIrohEndpoint() async throws {
    let endpoint = FakeEndpoint([.connect(FakeConnection()), .connect(FakeConnection())])
    let binds = Counter()
    let tunnel = IrohTunnel(clock: clock) { await binds.add(); return endpoint }

    let first = try await tunnel.openTunnel(to: ticket(one))
    let second = try await tunnel.openTunnel(to: ticket(two))

    #expect(first != second)
    #expect(await binds.count == 1)
    await tunnel.close()
  }

  // MARK: Failing

  @Test func anOpenThatGetsNoAnswerFailsAfterFiveSeconds() async throws {
    let endpoint = FakeEndpoint([.hang])
    let tunnel = tunnel(endpoint)
    let open = Task { try await tunnel.openTunnel(to: ticket()) }
    await endpoint.dialing(1)
    await clock.sleeping()
    clock.advance(by: .seconds(5))
    await #expect(throws: IrohTunnelError.timedOut) { try await open.value }
  }

  @Test func anEndpointThatNeverStartsFailsTheOpenWithinFiveSeconds() async throws {
    let tunnel = IrohTunnel(clock: clock) {
      await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
      throw Broken()
    }
    let open = Task { try await tunnel.openTunnel(to: ticket()) }
    await clock.sleeping(2)
    clock.advance(by: .seconds(5))
    await #expect(throws: IrohTunnelError.timedOut) { try await open.value }
  }

  /// A start that hangs isn't waited for again, and one that ends too late isn't left open.
  @Test func anEndpointThatNeverStartedIsStartedAgain() async throws {
    let binds = Counter()
    let gate = Gate()
    let late = FakeEndpoint([])
    let endpoint = FakeEndpoint([.connect(FakeConnection())])
    let tunnel = IrohTunnel(clock: clock) {
      await binds.add()
      if await binds.count > 1 { return endpoint }
      await gate.pass()
      return late
    }
    let open = Task { try await tunnel.openTunnel(to: ticket()) }
    await clock.sleeping(2)
    clock.advance(by: .seconds(3))
    await #expect(throws: IrohTunnelError.timedOut) { try await open.value }

    _ = try await tunnel.openTunnel(to: ticket())
    #expect(await binds.count == 2)
    await gate.open()
    await late.untilClosed()
    await tunnel.close()
  }

  @Test func closingDoesntWaitForAnEndpointThatNeverStarts() async throws {
    let tunnel = IrohTunnel(clock: clock) {
      await Gate().pass()
      throw Broken()
    }
    let open = Task { try await tunnel.openTunnel(to: ticket()) }
    await clock.sleeping(2)
    await tunnel.close()
    await #expect(throws: IrohTunnelError.closed) { try await tunnel.openTunnel(to: ticket()) }
    clock.advance(by: .seconds(5))
    await #expect(throws: IrohTunnelError.self) { try await open.value }
  }

  @Test func closingDoesntWaitForAnEndpointThatNeverCloses() async throws {
    let endpoint = FakeEndpoint([.connect(FakeConnection())], hangsOnClose: true)
    let tunnel = tunnel(endpoint)
    _ = try await tunnel.openTunnel(to: ticket())
    let close = Task { await tunnel.close() }
    await endpoint.untilClosed()
    await clock.sleeping()
    clock.advance(by: .seconds(5))
    await close.value
  }

  /// The dial under way uses the addresses of the ticket that started it.
  @Test func anOpenWithNewAddressesOutlivesAFailedDialToTheOldOnes() async throws {
    let gate = Gate()
    let endpoint = FakeEndpoint([.failAfter(gate), .connect(FakeConnection())])
    let (first, second) = try (HomeAddress(ticket(port: 49694)), HomeAddress(ticket(port: 50000)))
    let link = HomeLink(address: first, clock: clock) { endpoint }
    let old = Task { try await link.open(first, limit: .seconds(5)) }
    await endpoint.dialing(1)
    let new = Task { try await link.open(second, limit: .seconds(5)) }
    // The link takes the address and joins the dial in one step.
    while await link.address != second { await Task.yield() }
    await gate.open()

    await #expect(throws: IrohTunnelError.unreachable) { try await old.value }
    _ = try await new.value
    #expect(await endpoint.dialed.map(\.direct) == [["192.0.2.20:49694"], ["192.0.2.20:50000"]])
    await link.close()
  }

  @Test func aFailedDialCanBeTriedAgain() async throws {
    let tunnel = tunnel(FakeEndpoint([.fail, .connect(FakeConnection())]))
    await #expect(throws: IrohTunnelError.unreachable) { try await tunnel.openTunnel(to: ticket()) }
    _ = try await tunnel.openTunnel(to: ticket())
    await tunnel.close()
  }

  @Test func anEndpointThatFailsToStartIsStartedAgain() async throws {
    let binds = Counter()
    let endpoint = FakeEndpoint([.connect(FakeConnection())])
    let tunnel = IrohTunnel(clock: clock) {
      await binds.add()
      if await binds.count == 1 { throw Broken() }
      return endpoint
    }
    await #expect(throws: IrohTunnelError.unreachable) { try await tunnel.openTunnel(to: ticket()) }
    _ = try await tunnel.openTunnel(to: ticket())
    await tunnel.close()
  }

  @Test(arguments: [IrohTunnelError.invalidEndpoint, .timedOut, .unreachable, .cannotListen, .closed])
  func anErrorNamesNoAddressTicketOrRelay(error: IrohTunnelError) async throws {
    for text in ["\(error)", error.localizedDescription, String(reflecting: error)] {
      #expect(!text.contains("192.0.2") && !text.contains("relay.example") && !text.contains(one) && !text.contains("iroh1:"))
    }
  }

  @Test func aClosedTunnelOpensNothing() async throws {
    let connection = FakeConnection()
    let endpoint = FakeEndpoint([.connect(connection)])
    let tunnel = tunnel(endpoint)
    _ = try await tunnel.openTunnel(to: ticket())
    await tunnel.close()

    #expect(connection.isClosed)
    #expect(await endpoint.isClosed)
    await #expect(throws: IrohTunnelError.closed) { try await tunnel.openTunnel(to: ticket()) }
    #expect(await endpoint.dialed.count == 1)
  }

  // MARK: Forwarding

  @Test func eachConnectionIsOneStreamAndBytesPassBothWaysAsTheyAre() async throws {
    let home = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(home)]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))
    let bytes = Data((0...255).map { UInt8($0) })

    try await client.write(bytes)
    let stream = await home.nextStream()
    #expect(try await stream.sent.read() == bytes)
    await stream.answer.write(Data(bytes.reversed()))
    #expect(try await client.read().data == Data(bytes.reversed()))
    await tunnel.close()
  }

  @Test func theClientsEndPassesOnAndTheAnswerStillArrives() async throws {
    let home = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(home)]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))

    try await client.write(Data("ask".utf8))
    try await client.finish()
    let stream = await home.nextStream()
    #expect(try await stream.sent.readToEnd() == Data("ask".utf8))
    await stream.answer.write(Data("answer".utf8))
    await stream.answer.end()
    #expect(try await readToEnd(client) == Data("answer".utf8))
    await tunnel.close()
  }

  @Test func theHomeSidesEndPassesOnAndTheClientCanStillSend() async throws {
    let home = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(home)]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))

    try await client.write(Data("first".utf8))
    let stream = await home.nextStream()
    #expect(try await stream.sent.read() == Data("first".utf8))
    await stream.answer.write(Data("early".utf8))
    await stream.answer.end()
    #expect(try await readToEnd(client) == Data("early".utf8))
    try await client.write(Data("later".utf8))
    try await client.finish()
    #expect(try await stream.sent.readToEnd() == Data("later".utf8))
    await tunnel.close()
  }

  @Test func aStreamTheHomeSideBreaksBreaksTheClientsConnection() async throws {
    let home = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(home)]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))

    try await client.write(Data("ask".utf8))
    let stream = await home.nextStream()
    _ = try await stream.sent.read()
    await stream.answer.fail()
    await #expect(throws: (any Error).self) { try await readToEnd(client) }
    await tunnel.close()
  }

  /// A service may refuse a request before it has read all of it, such as with 401 or 413.
  @Test func anAnswerToARequestTheHomeStoppedReadingArrives() async throws {
    let home = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(home)]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))

    try await client.write(Data("first".utf8))
    let stream = await home.nextStream()
    #expect(try await stream.sent.read() == Data("first".utf8))
    await stream.refuse()
    try await client.write(Data("unwanted".utf8))
    await #expect(throws: Broken.self) { while try await !stream.sent.read().isEmpty {} }
    try await client.write(Data("unwanted".utf8))
    await stream.answer.write(Data("refused".utf8))
    await stream.answer.end()
    #expect(try await readToEnd(client) == Data("refused".utf8))
    await tunnel.close()
  }

  @Test func aHomeThatAllowsNoStreamBreaksTheConnection() async throws {
    let tunnel = tunnel(FakeEndpoint([.connect(FakeConnection(hasNoStreams: true))]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))
    await clock.sleeping()
    clock.advance(by: .milliseconds(500))
    await #expect(throws: (any Error).self) { try await readToEnd(client) }
    await tunnel.close()
  }

  // MARK: A home that goes away

  @Test func aHomeThatStopsAnsweringFailsTheRequestWithinFourSeconds() async throws {
    let home = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(home)]))
    let client = connect(try await tunnel.openTunnel(to: ticket()))

    try await client.write(Data("ask".utf8))
    _ = try await home.nextStream().sent.read()
    await tick(4)
    await home.untilClosed()
    await #expect(throws: (any Error).self) { try await readToEnd(client) }
    await tunnel.close()
  }

  /// URLSession sends a read that broke again at once: a dial for it would add 4 seconds.
  @Test func connectionsRightAfterASilentHomeAreBrokenWithoutADial() async throws {
    let home = FakeConnection()
    let endpoint = FakeEndpoint([.connect(home), .hang])
    let tunnel = tunnel(endpoint)
    let url = try await tunnel.openTunnel(to: ticket())
    let client = connect(url)
    try await client.write(Data("ask".utf8))
    _ = try await home.nextStream().sent.read()
    await tick(4)
    await #expect(throws: (any Error).self) { try await readToEnd(client) }

    let again = connect(url)
    await #expect(throws: (any Error).self) { try await readToEnd(again) }
    #expect(await endpoint.dialed.count == 1)
    await tunnel.close()
  }

  /// Moves the clock through `count` of the watch's looks.
  private func tick(_ count: Int) async {
    for _ in 0..<count {
      await clock.sleeping()
      clock.advance(by: .seconds(1))
    }
  }

  @Test func aSlowAnswerIsNotAHomeThatWentAway() async throws {
    let home = FakeConnection()
    let watch = LivenessWatch(connection: home, clock: clock)
    await watch.streamOpened()
    await watch.willSend()
    for _ in 0..<12 {
      // The acknowledgment, then iroh's heartbeats every 5 seconds, with no answer yet.
      home.receiveDatagram()
      await tick(5)
    }
    #expect(!home.isClosed)
    await watch.streamClosed()
  }

  @Test func aHomeThatGoesSilentWhileAStreamIsQuietIsClosed() async throws {
    let home = FakeConnection()
    let watch = LivenessWatch(connection: home, clock: clock)
    await watch.streamOpened()
    await watch.willSend()
    home.receiveDatagram()
    await tick(8)
    await clock.sleeping()
    #expect(!home.isClosed)
    clock.advance(by: .seconds(1))
    await home.untilClosed()
  }

  @Test func aSendAfterAnAnsweredOneIsWatchedFromItsOwnStart() async throws {
    let home = FakeConnection()
    let watch = LivenessWatch(connection: home, clock: clock)
    await watch.streamOpened()
    await watch.willSend()
    await tick(3)
    await clock.sleeping()
    home.receiveDatagram()
    await watch.willSend()
    await tick(3)
    await clock.sleeping()
    #expect(!home.isClosed)
    clock.advance(by: .seconds(1))
    await home.untilClosed()
  }

  @Test func aConnectionWithNoStreamIsNotWatched() async throws {
    let home = FakeConnection()
    let watch = LivenessWatch(connection: home, clock: clock)
    await watch.streamOpened()
    await watch.willSend()
    await clock.sleeping()
    await watch.streamClosed()
    #expect(clock.isIdle)
    clock.advance(by: .seconds(60))
    #expect(!home.isClosed)
  }

  @Test func theNextConnectionDialsAgainOnTheSameAddress() async throws {
    let gone = FakeConnection()
    let back = FakeConnection()
    let endpoint = FakeEndpoint([.connect(gone), .connect(back)])
    let tunnel = tunnel(endpoint)
    let url = try await tunnel.openTunnel(to: ticket())
    gone.close()

    let client = connect(url)
    try await client.write(Data("ask".utf8))
    #expect(try await back.nextStream().sent.read() == Data("ask".utf8))
    #expect(try await tunnel.openTunnel(to: ticket()) == url)
    #expect(await endpoint.dialed.count == 2)
    await tunnel.close()
  }

  @Test func aLaterTicketsAddressesAreUsedForTheNextDial() async throws {
    let gone = FakeConnection()
    let endpoint = FakeEndpoint([.connect(gone), .connect(FakeConnection())])
    let tunnel = tunnel(endpoint)
    _ = try await tunnel.openTunnel(to: ticket(port: 49694))
    gone.close()
    _ = try await tunnel.openTunnel(to: ticket(port: 50000))

    #expect(await endpoint.dialed.map(\.direct) == [["192.0.2.20:49694"], ["192.0.2.20:50000"]])
    await tunnel.close()
  }

  @Test func aConnectionThatCantReachTheHomeIsBrokenWithinFourSeconds() async throws {
    let gone = FakeConnection()
    let tunnel = tunnel(FakeEndpoint([.connect(gone), .hang]))
    let url = try await tunnel.openTunnel(to: ticket())
    gone.close()

    let client = connect(url)
    try await client.write(Data("ask".utf8))
    await clock.sleeping()
    clock.advance(by: .seconds(4))
    await #expect(throws: (any Error).self) { try await readToEnd(client) }
    await tunnel.close()
  }

  /// URLSession sends a read that broke twice more, and each would wait for a dial of its own.
  @Test func connectionsRightAfterAFailedDialAreBrokenWithoutAnother() async throws {
    let gone = FakeConnection()
    let back = FakeConnection()
    let endpoint = FakeEndpoint([.connect(gone), .fail, .connect(back)])
    let tunnel = tunnel(endpoint)
    let url = try await tunnel.openTunnel(to: ticket())
    gone.close()

    for _ in 0..<3 {
      let client = connect(url)
      await #expect(throws: (any Error).self) { try await readToEnd(client) }
    }
    #expect(await endpoint.dialed.count == 2)

    clock.advance(by: .seconds(2))
    let client = connect(url)
    try await client.write(Data("ask".utf8))
    #expect(try await back.nextStream().sent.read() == Data("ask".utf8))
    await tunnel.close()
  }

  @Test func anOpenRightAfterAFailedDialDialsAgain() async throws {
    let gone = FakeConnection()
    let endpoint = FakeEndpoint([.connect(gone), .fail, .connect(FakeConnection())])
    let tunnel = tunnel(endpoint)
    let url = try await tunnel.openTunnel(to: ticket())
    gone.close()
    let client = connect(url)
    await #expect(throws: (any Error).self) { try await readToEnd(client) }

    #expect(try await tunnel.openTunnel(to: ticket()) == url)
    #expect(await endpoint.dialed.count == 3)
    await tunnel.close()
  }

}

private actor Counter {
  private(set) var count = 0
  func add() { count += 1 }
}

/// This device's IPv4 addresses that aren't loopback.
private func otherAddresses() -> [String] {
  var list: UnsafeMutablePointer<ifaddrs>?
  guard getifaddrs(&list) == 0 else { return [] }
  defer { freeifaddrs(list) }
  return sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap { entry -> String? in
    guard let address = entry?.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
      Int32(entry!.pointee.ifa_flags) & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { return nil }
    var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
    return String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
  }
}
