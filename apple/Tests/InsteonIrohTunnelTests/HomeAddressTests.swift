import Foundation
import InsteonClient
import Testing

@testable import InsteonIrohTunnel

private let endpoint = "io9eqhr6dcprmdk339oi88xw6s5somikztzfkztxr8zygse8p43o"

@Suite("What a ticket gives the dialer", .timeLimit(.minutes(1)))
struct HomeAddressTests {

  @Test func itTakesTheFirstRelayAndEveryDirectAddress() throws {
    let ticket = try IrohTicket(parsing: "iroh1:\(endpoint),r=https://one.example/,r=https://two.example/,i=192.0.2.20:49694,i=[2001:db8::1]:49694")
    let address = try HomeAddress(ticket)

    #expect(address.id.count == 32)
    #expect(address.relay == "https://one.example/")
    #expect(address.direct == ["192.0.2.20:49694", "[2001:db8::1]:49694"])
  }

  @Test func aTicketWithOnlyAnEndpointNamesNoRelay() throws {
    let address = try HomeAddress(IrohTicket(parsing: "iroh1:\(endpoint)"))
    #expect(address.relay == nil && address.direct.isEmpty)
  }

  @Test func theEndpointIsReadFromZBase32() throws {
    // The z-base-32 of 32 zero bytes, and of 32 bytes of 0xFF: 51 full characters, then one bit.
    #expect(try HomeAddress(IrohTicket(parsing: "iroh1:" + String(repeating: "y", count: 52))).id == Data(repeating: 0, count: 32))
    #expect(try HomeAddress(IrohTicket(parsing: "iroh1:" + String(repeating: "9", count: 51) + "o")).id == Data(repeating: 0xFF, count: 32))
  }

  @Test func anEndpointWithBitsPastItsKeyIsRefused() throws {
    let ticket = try IrohTicket(parsing: "iroh1:" + String(repeating: "9", count: 52))
    #expect(throws: IrohTunnelError.invalidEndpoint) { try HomeAddress(ticket) }
  }

  @Test(arguments: [
    ("https://relay.example./", "https://relay.example/"),
    ("https://relay.example.:8443/path", "https://relay.example:8443/path"),
    ("https://relay.example/", "https://relay.example/"),
    ("https://relay.example/a./b", "https://relay.example/a./b"),
    ("http://192.0.2.20:3340/", "http://192.0.2.20:3340/")
  ])
  func aDotThatEndsARelaysHostIsDropped(relay: String, expected: String) throws {
    #expect(withoutTrailingDot(relay) == expected)
    #expect(try HomeAddress(IrohTicket(parsing: "iroh1:\(endpoint),r=\(relay)")).relay == expected)
  }

  /// The home publishes its relay as iroh spells it. A second spelling would be a second relay.
  @Test func aRelayThatIrohKnowsIsSpelledAsIrohDoes() {
    let known = ["https://one.example./", "https://two.example/"]
    #expect(spelled("https://one.example/", as: known) == "https://one.example./")
    #expect(spelled("https://two.example/", as: known) == "https://two.example/")
    #expect(spelled("https://own.example/", as: known) == "https://own.example/")
  }

}
