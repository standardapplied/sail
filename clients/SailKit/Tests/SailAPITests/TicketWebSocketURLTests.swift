import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// Tickets with and without the server's optional `ws_url` (WIRE.md 4zc): the bodies are this client's own fixtures, shaped by the
/// contract, and the server's recorded tickets with one (`wire-next/*-ticket-ws.json`).
@Suite struct TicketWebSocketURLTests {
    private static let wss = "wss://sa.sail.standardapplied.com/v1/terminal/ws"
    private static let base = #""ticket":"rt-abc","address":"10.0.0.5:7072","expires_at":"2030-01-01T00:00:00.000Z""#
    private static let place = #""place":{"project":"acme","workspace":"try"}"#

    private func decode<Value: Decodable>(_ type: Value.Type, _ body: String) throws -> Value {
        try SailJSON.decode(type, from: Data(#"{"schema_version":1,\#(body)}"#.utf8), route: "client fixture")
    }

    @Test func aTerminalTicketCarriesItsWebSocketURLWhenTheServerSentOne() throws {
        #expect(try decode(TerminalTicket.self, Self.base + #","ws_url":"\#(Self.wss)""#).wsURL == Self.wss)
        #expect(try decode(TerminalTicket.self, Self.base).wsURL == nil)
    }

    @Test func aThreadTerminalTicketCarriesItAndHandsItOnAsATerminalTicket() throws {
        let body = Self.base + #","session":"s1","start":"open","#  + Self.place
        let with = try decode(ThreadTerminalTicket.self, body + #","ws_url":"\#(Self.wss)""#)
        #expect(with.wsURL == Self.wss && with.terminal.wsURL == Self.wss)
        #expect(try decode(ThreadTerminalTicket.self, body).terminal.wsURL == nil)
    }

    @Test func aThreadFilesTicketCarriesItAndHandsItOnAsATerminalTicket() throws {
        let body = Self.base + "," + Self.place
        let with = try decode(ThreadFilesTicket.self, body + #","ws_url":"\#(Self.wss)""#)
        #expect(with.wsURL == Self.wss && with.terminal.wsURL == Self.wss)
        #expect(try decode(ThreadFilesTicket.self, body).terminal.wsURL == nil)
    }

    private func recorded<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value {
        try SailJSON.decode(type, from: try Exchange(name, in: "wire-next").body, route: name)
    }

    @Test func theRecordedTerminalTicketCarriesItsWebSocketURL() throws {
        #expect(try recorded(TerminalTicket.self, "terminal-ticket-ws").wsURL == Self.wss)
    }

    @Test(arguments: ["thread-terminal-ticket-ws", "environment-template-terminal-ticket-ws"])
    func aRecordedThreadTerminalTicketCarriesItsWebSocketURL(name: String) throws {
        let ticket = try recorded(ThreadTerminalTicket.self, name)
        #expect(ticket.wsURL == Self.wss && ticket.terminal.wsURL == Self.wss)
    }

    @Test func theRecordedThreadFilesTicketCarriesItsWebSocketURL() throws {
        let ticket = try recorded(ThreadFilesTicket.self, "thread-files-ticket-ws")
        #expect(ticket.wsURL == Self.wss && ticket.terminal.wsURL == Self.wss)
    }
}
