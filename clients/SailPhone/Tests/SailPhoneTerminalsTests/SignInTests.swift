import Foundation
import SailAPI
import SailKitTestSupport
import SailPanels
import SailTerminal
import SailTouchChat
import Testing
@testable import SailPhoneTerminals

/// A sign-in to a harness, asked from a row (WIRE.md 4u): one at a time by harness; its terminal held, started and shown where the
/// person's terminals are, called by its harness; refused in the server's words (the recorded refusals), or not answered, which asking
/// again may mend. The ticket is a credential: no test here names it or prints it.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SignInTests {
    @Test func aSignInIsAskedOnceItsTerminalHeldStartedAndShownAndTheRowTold() async throws {
        let (bench, _) = await Bench.make([])
        var shown: [String] = [], opened = 0
        bench.hub.showsTerminal = { shown.append($0) }
        bench.links.gated = true
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil) { opened += 1 }
        #expect(bench.hub.standing(of: "claude-code") == .asking)
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil) { opened += 1 }
        #expect(await Wait.until { bench.links.waits == 1 })
        #expect(bench.links.signIns.count == 1, "one sign-in of a harness at a time")
        bench.links.answer(0, nil)
        #expect(await Wait.until { opened == 1 })
        let id = CloudTerminalsModel.id(thread: TerminalsHub.signInPlace, session: "signin-00000001")
        #expect(shown == [id] && bench.hub.standing(of: "claude-code") == nil)
        #expect(bench.hub.entries[id] == .held && bench.hub.title(of: id) == "Sign in to Claude Code")
        #expect(bench.links.link("signin-00000001")?.calls == ["start"])
        bench.hub.open(id)
        #expect(bench.links.link("signin-00000001")?.calls == ["start", "shown:true"], "its page shows the session held, never attached again")
        #expect(bench.links.attached.isEmpty)
    }

    @Test func aSignInFromANoteNamesItsThread() async {
        let (bench, _) = await Bench.make([])
        bench.hub.signIn(to: "codex", named: "Codex", thread: Bench.thread) {}
        #expect(await Wait.until { bench.hub.standing(of: "codex") == nil })
        #expect(bench.links.signIns.map(\.thread) == [Bench.thread] && bench.links.signIns.map(\.harness) == ["codex"])
        #expect(bench.hub.entries[CloudTerminalsModel.id(thread: Bench.thread, session: "signin-00000001")] == .held)
    }

    @Test func aRefusalIsSaidInTheServersWordsAndANoAnswerSaysSoAndEitherIsAskedAgain() async {
        let (bench, _) = await Bench.make([])
        var opened = 0
        bench.links.refuse = .refused(Refusal(code: .known(.forbidden), message: "Only the thread's owner opens its Terminal and Files."))
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread) { opened += 1 }
        #expect(await Wait.until { bench.hub.standing(of: "claude-code") != .asking })
        #expect(bench.hub.standing(of: "claude-code") == .refused("Only the thread's owner opens its Terminal and Files."))
        bench.links.refuse = .unreachable("The server did not answer.")
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread) { opened += 1 }
        #expect(await Wait.until { bench.hub.standing(of: "claude-code") != .asking })
        if case .unanswered? = bench.hub.standing(of: "claude-code") {} else { Issue.record("no answer is said as none") }
        bench.links.refuse = nil
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: Bench.thread) { opened += 1 }
        #expect(await Wait.until { opened == 1 })
        #expect(bench.hub.standing(of: "claude-code") == nil && bench.links.signIns.count == 3)
    }

    @Test func noOneSignedInAsksNothing() async {
        let (bench, _) = await Bench.make([], signedIn: false)
        bench.hub.signIn(to: "claude-code", named: "Claude Code", thread: nil) {}
        #expect(bench.hub.standing(of: "claude-code") == nil && bench.links.signIns.isEmpty)
    }

    // MARK: The wire

    private func live(_ exchanges: [Exchange]) -> (LiveTerminalLinks, RecordedServer, Reach) {
        let server = RecordedServer(exchanges)
        let reach = Reach(handle: "sam", client: SailClient(transport: server, token: "t"))
        return (LiveTerminalLinks(current: { reach }), server, reach)
    }

    /// The recorded sign-in ticket, asked as the server recorded it (with no thread, and from a note with its thread): the session it
    /// names is opened, not yet started, which presenting the ticket waits for.
    @Test(arguments: [("agent-sign-in-ticket", nil, "signin-00000001"), ("agent-sign-in-ticket-thread", "00000000-0000-7000-8000-000000000067", "signin-00000002")])
    func theRecordedTicketIsAskedAsRecordedAndOpensItsSession(name: String, thread: String?, session: String) async throws {
        let exchange = try Exchange(name, in: "wire")
        let (links, server, reach) = live([exchange])
        let made = try await links.signIn(to: "claude-code", thread: thread, reach: reach)
        let request = try #require(await server.requests.first)
        #expect(request.method.rawValue == exchange.method && request.path == exchange.path)
        let sent = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? NSDictionary
        let recorded = try JSONSerialization.jsonObject(with: exchange.requestBody ?? Data()) as? NSDictionary
        #expect(sent == recorded)
        #expect(made.session == session)
        made.link.detach()
    }

    @Test(arguments: [
        ("refusal-agent-sign-in-not-owner", "claude-code", "00000000-0000-7000-8000-000000000067", "Only the thread's owner opens its Terminal and Files."),
        ("refusal-agent-sign-in-unknown", "unknown-agent", nil, "No agent named 'unknown-agent'."),
    ])
    func theRecordedRefusalsAreSaidInTheServersWords(name: String, harness: String, thread: String?, words: String) async throws {
        let (links, _, reach) = live([try Exchange(name, in: "wire")])
        let hub = TerminalsHub(links: links, reach: { reach })
        hub.signIn(to: harness, named: "Claude Code", thread: thread) {}
        #expect(await Wait.until { hub.standing(of: harness) != .asking })
        #expect(hub.standing(of: harness) == .refused(words))
    }

    /// A sign-in's ticket is presented once: a connection that dropped asks no other, as none reaches the sign-in open (WIRE.md 4u).
    @Test func aSignInsTicketIsPresentedOnceAndAReconnectIsToldToSignInAgain() async throws {
        let first = TerminalTicket(ticket: "t", address: "127.0.0.1:7900", expiresAt: .distantFuture)
        let tickets = SignInTickets(first)
        let given = try await tickets.ticket(for: .open(project: "acme", workspace: "try"))
        let same = given == first
        #expect(same, "the ticket it was opened with")
        await #expect(throws: SailError.refused(SignInTickets.lost)) { try await tickets.ticket(for: .attach(session: "signin-00000001")) }
    }
}
