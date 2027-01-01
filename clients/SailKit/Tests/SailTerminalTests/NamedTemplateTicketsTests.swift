import Foundation
import SailAPI
import SailKitTestSupport
@testable import SailTerminal
import Testing

/// The tickets of the terminal into a named template (``NamedTemplateTickets``): the first handed once, and before every other the
/// template read, since nothing may tell of its edit.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct NamedTemplateTicketsTests {
    static let read = "GET /v1/templates/web", asks = "POST /v1/templates/web/terminal:ticket"
    static let first = TerminalTicket(ticket: "first", address: "127.0.0.1:7900", expiresAt: Date(timeIntervalSince1970: 1_800_000_000))

    final class Pressed: @unchecked Sendable {
        var pressed = false
    }

    private static func tickets(_ desk: StreamDesk, _ pressed: Pressed) -> NamedTemplateTickets {
        let client = SailClient(transport: desk, token: "tok")
        return NamedTemplateTickets(
            slug: "web", handle: "grace", me: TemplateWire.bob, first: first,
            pressed: { defer { pressed.pressed = false }; return pressed.pressed }, current: { ("grace", client) }
        )
    }

    private static func web(_ editor: String?, phase: String = "open") throws -> HTTPResponse {
        try TemplateWire.answer(try TemplateWire.object("web", standing: TemplateWire.standing("ready", version: "v1", editing: editor, phase: phase)), seq: 4)
    }

    @Test func eachReconnectReadsTheTemplateAndAsksOnlyWhileTheEditIsTheirs() async throws {
        let desk = StreamDesk(), tickets = Self.tickets(desk, Pressed())
        #expect(try await tickets.ticket(for: .attach(session: "s1")) == Self.first && desk.requests.withLock { $0 }.isEmpty)
        let asking = Task { try await tickets.ticket(for: .attach(session: "s1")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.bob))
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == Self.asks && String(decoding: asked.request.body ?? Data(), as: UTF8.self) == #"{"session":"s1"}"#)
        let answer = try Wire.answer("environment-template-terminal-ticket", seq: 9)
        asked.answer(answer)
        #expect(try await asking.awaited == (try Endpoint.namedTemplateTerminalTicket("web").decode(answer).terminal))
        let refused = Task { try await tickets.ticket(for: .attach(session: "s1")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.ada))
        await #expect(throws: SailError.refused(TemplateTickets.notEditing)) { try await refused.awaited }
        #expect(desk.requests.withLock { $0 } == [Self.read, Self.asks, Self.read])
    }

    /// A ticket starts a stopped template, which only a person's press may.
    @Test func aStoppedTemplateIsAskedATicketOnlyWherePressed() async throws {
        let desk = StreamDesk(), pressed = Pressed(), tickets = Self.tickets(desk, pressed)
        _ = try await tickets.ticket(for: .attach(session: "s1"))
        let waiting = Task { try await tickets.ticket(for: .open(project: "web", workspace: "-tmpl")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.bob, phase: "stopped"))
        await #expect(throws: SailError.refused(TemplateTickets.stopped)) { try await waiting.awaited }
        pressed.pressed = true
        let started = Task { try await tickets.ticket(for: .open(project: "web", workspace: "-tmpl")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.bob, phase: "stopped"))
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == Self.asks)
        asked.answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await started.awaited
        await #expect(throws: SailError.refused(TemplateTickets.noFiles)) { try await tickets.ticket(for: .files(project: "web", workspace: "-tmpl")) }
    }

    /// A press is spent by the next ticket, whatever the template was doing, so one made while it ran starts no later stop.
    @Test func aPressMadeWhileItRunsStartsNoLaterStop() async throws {
        let desk = StreamDesk(), pressed = Pressed(), tickets = Self.tickets(desk, pressed)
        _ = try await tickets.ticket(for: .attach(session: "s1"))
        pressed.pressed = true
        let running = Task { try await tickets.ticket(for: .attach(session: "s1")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.bob))
        try #require(await desk.asked.next()).answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await running.awaited
        let later = Task { try await tickets.ticket(for: .attach(session: "s1")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.bob, phase: "stopped"))
        await #expect(throws: SailError.refused(TemplateTickets.stopped)) { try await later.awaited }
    }

    @Test func aReadThatFailsIsItsFailureAndKeepsThePress() async throws {
        let desk = StreamDesk(), pressed = Pressed(), tickets = Self.tickets(desk, pressed)
        _ = try await tickets.ticket(for: .attach(session: "s1"))
        pressed.pressed = true
        let lost = Task { try await tickets.ticket(for: .attach(session: "s1")) }
        try #require(await desk.asked.next()).reply(.failure(.unreachable("cut")))
        await #expect(throws: SailError.unreachable("cut")) { try await lost.awaited }
        let again = Task { try await tickets.ticket(for: .attach(session: "s1")) }
        try #require(await desk.asked.next()).answer(try Self.web(TemplateWire.bob, phase: "stopped"))
        let asked = try #require(await desk.asked.next())
        #expect(asked.line == Self.asks)
        asked.answer(try Wire.answer("environment-template-terminal-ticket", seq: 9))
        _ = try await again.awaited
    }

    @Test(arguments: [nil, "ada"] as [String?]) func nothingIsAskedSignedOutOrAsAnother(_ signedIn: String?) async throws {
        let desk = StreamDesk(), client = SailClient(transport: desk, token: "tok")
        let tickets = NamedTemplateTickets(
            slug: "web", handle: "grace", me: TemplateWire.bob, first: Self.first, pressed: { true }, current: { signedIn.map { ($0, client) } }
        )
        _ = try await tickets.ticket(for: .attach(session: "s1"))
        let expected = signedIn.map { SailError.signIn(.another(owner: "grace", signedIn: $0)) } ?? .signIn(.signedOut)
        await #expect(throws: expected) { try await tickets.ticket(for: .attach(session: "s1")) }
        #expect(desk.requests.withLock { $0 }.isEmpty)
    }

}
